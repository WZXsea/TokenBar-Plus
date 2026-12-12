//! Antigravity conversation parsing.
//!
//! Antigravity keeps one SQLite database per conversation under
//! `~/.gemini/antigravity/conversations`. Steps, generation metadata, and the
//! workspace record are stored as protobuf blobs whose schema Google does not
//! publish, so every field number lives in this adapter and the rest of
//! TokenBar only sees disjoint token buckets.

mod fingerprint;
mod proto;

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

use chrono::NaiveDate;
use rayon::prelude::*;
use rusqlite::{types::ValueRef, Connection, OpenFlags, Row};

use crate::parse_cache::{CachedMessage, FileRead, ParseCache};
use crate::pricing::{AnthropicPricing, GooglePricing};
use crate::usage::{
    content_preview_from_str, normalize_workspace_key, workspace_label_from_key, CostSource,
    TokenBreakdown, UnifiedMessage,
};
use crate::{RequestDetail, SessionTitleMap};

/// `step_type` values used by the conversation log.
const STEP_TYPE_USER_MESSAGE: i64 = 14;
const STEP_TYPE_CONVERSATION_START: i64 = 23;
const STEP_TYPE_MODEL_RESPONSE: i64 = 15;

/// `StepMetadata` field numbers.
const META_STARTED_AT: u32 = 1;
const META_FIRST_TOKEN_AT: u32 = 6;
const META_FINISHED_AT: u32 = 8;
const META_USAGE: u32 = 9;
const META_MODEL_KEY: u32 = 11;
const META_TITLE_USAGE: u32 = 28;

/// `Usage` field numbers.
const USAGE_MODEL_KEY: u32 = 1;
const USAGE_INPUT: u32 = 2;
const USAGE_OUTPUT_TOTAL: u32 = 3;
const USAGE_CACHE_READ: u32 = 5;
const USAGE_REASONING: u32 = 9;
const USAGE_OUTPUT_TEXT: u32 = 10;

/// `StepPayload` field numbers.
const PAYLOAD_USER_MESSAGE: u32 = 19;
const PAYLOAD_MODEL_RESPONSE: u32 = 20;
const PAYLOAD_CONVERSATION_START: u32 = 30;
const ACCOUNTING_CACHE_KIND: &str = "antigravity";

#[derive(Debug, Clone, Default)]
pub struct LocalParseOptions {
    pub home_dir: Option<String>,
    pub use_env_roots: bool,
    pub since: Option<String>,
    pub until: Option<String>,
}

#[derive(Debug, Clone, Default)]
struct ConversationMetadata {
    conversation_id: String,
    workspace_key: Option<String>,
    workspace_label: Option<String>,
}

#[derive(Debug, Clone, Default)]
struct StepRecord<'a> {
    index: i64,
    step_type: i64,
    started_at_ms: Option<i64>,
    first_token_at_ms: Option<i64>,
    finished_at_ms: Option<i64>,
    model_key: Option<u64>,
    usage: Option<TokenBreakdown>,
    is_model_response: bool,
    prompt: Option<&'a str>,
    output: Option<&'a str>,
}

pub fn parse_local_antigravity_messages(
    options: LocalParseOptions,
    anthropic_pricing: &AnthropicPricing,
    google_pricing: &GooglePricing,
) -> Result<Vec<UnifiedMessage>, String> {
    let root = antigravity_home(&options).ok_or("could not resolve the home directory")?;
    let paths = discover_conversation_files(&root, options.since.as_deref());
    let cache = ParseCache::for_home(root);
    let parsed = paths
        .par_iter()
        .map(|path| cached_conversation_file(&cache, path).unwrap_or_default())
        .collect::<Vec<_>>();

    let mut messages = Vec::new();
    let mut dedup_keys = HashSet::new();
    for (path, file_messages) in paths.iter().zip(parsed) {
        let path_text = path.to_string_lossy().into_owned();
        for message in file_messages {
            let mut message = UnifiedMessage::from(message);
            message.refresh_derived_fields();
            message.session_path = Some(path_text.clone());
            if message
                .dedup_key
                .as_ref()
                .is_some_and(|key| !dedup_keys.insert(key.clone()))
            {
                continue;
            }
            // Antigravity runs both Gemini and Claude models, so each request is
            // priced from the catalog that actually owns its model.
            let costs = if message.provider_id == "anthropic" {
                anthropic_pricing.calculate_token_costs(&message.model_id, &message.tokens)
            } else {
                google_pricing.calculate_token_costs(&message.model_id, &message.tokens)
            };
            if let Some(costs) = costs {
                message.cost = costs.total();
                message.token_costs = Some(costs);
                message.cost_source = CostSource::Estimated;
            }
            messages.push(message);
        }
    }

    if let Some(since) = options.since.as_deref() {
        messages.retain(|message| message.date.as_str() >= since);
    }
    if let Some(until) = options.until.as_deref() {
        messages.retain(|message| message.date.as_str() <= until);
    }
    Ok(messages)
}

/// Reads the conversation titles Antigravity keeps in its summary index.
pub fn load_antigravity_session_titles(options: &LocalParseOptions) -> SessionTitleMap {
    let mut titles = SessionTitleMap::new();
    let Some(root) = antigravity_home(options) else {
        return titles;
    };
    let Ok(blob) = fs::read(root.join("agyhub_summaries_proto.pb")) else {
        return titles;
    };
    for (number, value) in proto::fields(&blob) {
        if number != 1 {
            continue;
        }
        let Some(entry) = value.as_bytes() else {
            continue;
        };
        let Some(conversation_id) = proto::string(entry, &[1]) else {
            continue;
        };
        let Some(title) = proto::string(entry, &[2, 1]) else {
            continue;
        };
        titles.insert(
            ("antigravity".to_string(), conversation_id.to_string()),
            title.trim().to_string(),
        );
    }
    titles
}

pub fn extract_request_detail(
    session_path: &Path,
    start_ms: i64,
    end_ms: i64,
) -> Result<RequestDetail, String> {
    if start_ms > end_ms {
        return Err("request start must not be after request end".to_string());
    }
    let connection = open_readonly(session_path)?;
    let mut prompt: Option<String> = None;
    let mut output = String::new();
    read_steps(&connection, |step| {
        let timestamp = step.finished_at_ms.or(step.started_at_ms);
        if let Some(text) = step.prompt {
            // A turn spans several steps, so keep the newest prompt that opened
            // at or before the request window.
            if timestamp.is_none_or(|value| value <= end_ms) && output.is_empty() {
                prompt = Some(text.to_string());
            }
            return;
        }
        let Some(timestamp) = timestamp else {
            return;
        };
        if !step.is_model_response || timestamp < start_ms || timestamp > end_ms {
            return;
        }
        if let Some(text) = step.output {
            if !output.is_empty() {
                output.push_str("\n\n");
            }
            output.push_str(text);
        }
    })?;

    Ok(RequestDetail {
        prompt,
        output: (!output.is_empty()).then_some(output),
    })
}

fn antigravity_home(options: &LocalParseOptions) -> Option<PathBuf> {
    if let Some(home_dir) = options.home_dir.as_deref() {
        return Some(PathBuf::from(home_dir).join(".gemini").join("antigravity"));
    }
    if options.use_env_roots {
        if let Some(root) = std::env::var_os("ANTIGRAVITY_HOME")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
        {
            return Some(root);
        }
    }
    std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
        .map(|home| home.join(".gemini").join("antigravity"))
}

fn discover_conversation_files(root: &Path, since: Option<&str>) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(root.join("conversations")) else {
        return Vec::new();
    };
    let mut files = entries
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .filter(|path| {
            path.is_file() && path.extension().and_then(|value| value.to_str()) == Some("db")
        })
        .collect::<Vec<_>>();

    if let Some(since) = since.and_then(|value| NaiveDate::parse_from_str(value, "%Y-%m-%d").ok()) {
        files.retain(|path| {
            newest_modified_date(path)
                .map(|date| date >= since)
                .unwrap_or(true)
        });
    }
    files.sort();
    files.dedup();
    files
}

/// Antigravity writes through WAL, so a stale `.db` mtime can hide fresh turns.
fn newest_modified_date(path: &Path) -> Option<NaiveDate> {
    let mut newest = None;
    for candidate in [
        path.to_path_buf(),
        append_extension(path, "-wal"),
        append_extension(path, "-shm"),
    ] {
        let Some(modified) = candidate
            .metadata()
            .and_then(|metadata| metadata.modified())
            .ok()
            .map(chrono::DateTime::<chrono::Local>::from)
            .map(|timestamp| timestamp.date_naive())
        else {
            continue;
        };
        newest = Some(newest.map_or(modified, |current: NaiveDate| current.max(modified)));
    }
    newest
}

fn append_extension(path: &Path, suffix: &str) -> PathBuf {
    let mut name = path.as_os_str().to_os_string();
    name.push(suffix);
    PathBuf::from(name)
}

/// Opens the conversation read-only so a running Antigravity keeps ownership of
/// the database.
fn open_readonly(path: &Path) -> Result<Connection, String> {
    Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(|error| {
        format!(
            "could not open Antigravity conversation {}: {error}",
            path.display()
        )
    })
}

fn cached_conversation_file(cache: &ParseCache, path: &Path) -> Result<Vec<CachedMessage>, String> {
    let before = fingerprint::read(path);
    if let Some(stamp) = before.as_ref() {
        if let Some(messages) = cache.load(ACCOUNTING_CACHE_KIND, path, stamp) {
            if fingerprint::read(path).as_ref() == Some(stamp) {
                return Ok(messages);
            }
        }
    }
    let read = parse_conversation_file(path)?;
    if let Some(stamp) =
        before.filter(|stamp| read.complete && fingerprint::read(path).as_ref() == Some(stamp))
    {
        cache.store(ACCOUNTING_CACHE_KIND, path, &stamp, &read.value);
    }
    Ok(read.value)
}

fn parse_conversation_file(path: &Path) -> Result<FileRead<Vec<CachedMessage>>, String> {
    let mut connection = open_readonly(path)?;
    // Read the three tables as one committed snapshot, even during a WAL write.
    let snapshot = connection
        .transaction()
        .map_err(|error| error.to_string())?;
    let metadata = read_conversation_metadata(&snapshot, path);
    let models = read_model_names(&snapshot);
    let messages = build_messages(&snapshot, &metadata.value, &models.value)?;
    snapshot.commit().map_err(|error| error.to_string())?;
    Ok(FileRead {
        value: messages.value,
        complete: metadata.complete && messages.complete && models.complete,
    })
}

fn read_conversation_metadata(
    connection: &Connection,
    path: &Path,
) -> FileRead<ConversationMetadata> {
    let conversation_id = path
        .file_stem()
        .and_then(|value| value.to_str())
        .unwrap_or("unknown")
        .to_string();
    let mut workspace_key = None;
    let complete = visit_optional_blobs(
        connection,
        "SELECT data FROM trajectory_metadata_blob",
        |blob| {
            workspace_key = proto::string(blob, &[7])
                .or_else(|| proto::string(blob, &[1, 1]))
                .and_then(strip_file_scheme)
                .and_then(|value| normalize_workspace_key(&value));
            false
        },
    );
    let workspace_label = workspace_key.as_deref().and_then(workspace_label_from_key);
    FileRead {
        value: ConversationMetadata {
            conversation_id,
            workspace_key,
            workspace_label,
        },
        complete,
    }
}

fn strip_file_scheme(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    let path = trimmed.strip_prefix("file://").unwrap_or(trimmed);
    (!path.is_empty()).then(|| path.to_string())
}

fn read_steps(
    connection: &Connection,
    mut visit: impl FnMut(StepRecord<'_>),
) -> Result<bool, String> {
    #[cfg(test)]
    tests::STEP_SCANS.with(|count| count.set(count.get() + 1));

    let mut statement = connection
        .prepare("SELECT idx, step_type, metadata, step_payload FROM steps ORDER BY idx")
        .map_err(|error| format!("could not read Antigravity steps: {error}"))?;
    let rows = statement
        .query_map([], |row| {
            let index = row.get(0)?;
            let step_type = row.get(1)?;
            let metadata = read_blob(row, 2)?;
            let payload = read_blob(row, 3)?;
            // These slices borrow the current SQLite row. Callers copy only
            // the previews or request detail they need before advancing it.
            visit(StepRecord {
                index,
                step_type,
                started_at_ms: proto::timestamp_ms(metadata, &[META_STARTED_AT]),
                first_token_at_ms: proto::timestamp_ms(metadata, &[META_FIRST_TOKEN_AT]),
                finished_at_ms: proto::timestamp_ms(metadata, &[META_FINISHED_AT]),
                model_key: proto::varint(metadata, &[META_MODEL_KEY])
                    .or_else(|| proto::varint(metadata, &[META_USAGE, USAGE_MODEL_KEY])),
                usage: read_usage(metadata),
                is_model_response: step_type == STEP_TYPE_MODEL_RESPONSE,
                prompt: read_prompt(step_type, payload),
                output: read_output(step_type, payload),
            });
            Ok(())
        })
        .map_err(|error| format!("could not read Antigravity steps: {error}"))?;

    let mut complete = true;
    for row in rows {
        complete &= row.is_ok();
    }
    Ok(complete)
}

fn read_blob<'row>(row: &'row Row<'_>, column: usize) -> rusqlite::Result<&'row [u8]> {
    match row.get_ref(column)? {
        ValueRef::Blob(bytes) => Ok(bytes),
        ValueRef::Null => Ok(&[]),
        value => Err(rusqlite::Error::InvalidColumnType(
            column,
            row.as_ref().column_name(column)?.to_string(),
            value.data_type(),
        )),
    }
}

fn read_usage(metadata: &[u8]) -> Option<TokenBreakdown> {
    let usage = proto::message(metadata, &[META_USAGE])
        .or_else(|| proto::message(metadata, &[META_TITLE_USAGE, 2]))?;
    let input = proto::integer(usage, &[USAGE_INPUT])
        .unwrap_or_default()
        .max(0);
    let cache_read = proto::integer(usage, &[USAGE_CACHE_READ])
        .unwrap_or_default()
        .max(0);
    let reasoning = proto::integer(usage, &[USAGE_REASONING])
        .unwrap_or_default()
        .max(0);
    let output_total = proto::integer(usage, &[USAGE_OUTPUT_TOTAL])
        .unwrap_or_default()
        .max(0);
    // `USAGE_OUTPUT_TEXT` counts only the visible answer, so fall back to the
    // reported total minus reasoning when Antigravity omits it.
    let output = proto::integer(usage, &[USAGE_OUTPUT_TEXT])
        .filter(|value| *value >= 0)
        .unwrap_or_else(|| output_total.saturating_sub(reasoning))
        .max(0);
    let tokens = TokenBreakdown {
        input,
        output,
        cache_read,
        cache_write: 0,
        reasoning,
    };
    (tokens.total() > 0).then_some(tokens)
}

fn read_prompt(step_type: i64, payload: &[u8]) -> Option<&str> {
    match step_type {
        STEP_TYPE_USER_MESSAGE => proto::string(payload, &[PAYLOAD_USER_MESSAGE, 2])
            .or_else(|| proto::string(payload, &[PAYLOAD_USER_MESSAGE, 3, 1])),
        STEP_TYPE_CONVERSATION_START => proto::string(payload, &[PAYLOAD_CONVERSATION_START, 19]),
        _ => None,
    }
}

fn read_output(step_type: i64, payload: &[u8]) -> Option<&str> {
    if step_type != STEP_TYPE_MODEL_RESPONSE {
        return None;
    }
    let response = proto::message(payload, &[PAYLOAD_MODEL_RESPONSE])?;
    proto::string(response, &[8]).or_else(|| proto::string(response, &[3]))
}

/// Maps Antigravity's numeric model key to the model name recorded alongside
/// each generation.
fn read_model_names(connection: &Connection) -> FileRead<HashMap<u64, String>> {
    let mut names = HashMap::new();
    let complete = visit_optional_blobs(connection, "SELECT data FROM gen_metadata", |blob| {
        if let Some(generation) = proto::message(blob, &[1]) {
            let key = proto::varint(generation, &[4, USAGE_MODEL_KEY])
                .or_else(|| proto::varint(generation, &[3]));
            if let (Some(key), Some(model)) = (key, proto::string(generation, &[19])) {
                names.entry(key).or_insert_with(|| model.to_string());
            }
        }
        true
    });
    FileRead {
        value: names,
        complete,
    }
}

fn visit_optional_blobs(
    connection: &Connection,
    sql: &str,
    mut visit: impl FnMut(&[u8]) -> bool,
) -> bool {
    let mut statement = match connection.prepare(sql) {
        Ok(statement) => statement,
        // Some conversations lack these optional tables entirely.
        Err(rusqlite::Error::SqliteFailure(error, Some(message)))
            if error.extended_code == rusqlite::ffi::SQLITE_ERROR
                && message.starts_with("no such table: ") =>
        {
            return true
        }
        Err(_) => return false,
    };
    let Ok(rows) = statement.query_map([], |row| row.get::<_, Vec<u8>>(0)) else {
        return false;
    };
    let mut complete = true;
    for row in rows {
        match row {
            Ok(blob) if !visit(&blob) => break,
            Ok(_) => (),
            Err(_) => complete = false,
        }
    }
    complete
}

fn build_messages(
    connection: &Connection,
    metadata: &ConversationMetadata,
    models: &HashMap<u64, String>,
) -> Result<FileRead<Vec<CachedMessage>>, String> {
    let mut messages = Vec::new();
    let mut pending_preview = None;
    let mut has_prompt = false;
    let mut turn_started_at_ms: Option<i64> = None;
    let mut awaiting_turn_start = false;

    let complete = read_steps(connection, |step| {
        if let Some(prompt) = step.prompt {
            // A conversation opens with the same text on both the user step and
            // the title step. Even a prompt with no preview starts the turn.
            if step.step_type == STEP_TYPE_USER_MESSAGE || !has_prompt {
                pending_preview = content_preview_from_str(prompt);
                has_prompt = true;
                turn_started_at_ms = step.started_at_ms;
                awaiting_turn_start = true;
            }
        }
        let Some(timestamp) = step.finished_at_ms.or(step.started_at_ms) else {
            return;
        };
        let Some(tokens) = &step.usage else {
            return;
        };
        let model_id = resolve_model_id(&step, models);
        let mut message = UnifiedMessage::new_with_agent(
            "antigravity",
            model_id.clone(),
            provider_for_model(&model_id),
            metadata.conversation_id.clone(),
            timestamp,
            tokens.clone(),
            0.0,
            None,
        );
        message.physical_session_id = Some(metadata.conversation_id.clone());
        message.set_workspace(
            metadata.workspace_key.clone(),
            metadata.workspace_label.clone(),
        );
        message.model_duration_ms = step
            .started_at_ms
            .and_then(|started| step.finished_at_ms.map(|ended| ended - started))
            .filter(|duration| *duration > 0);
        message.time_to_first_token_ms = step
            .started_at_ms
            .and_then(|started| step.first_token_at_ms.map(|first| first - started))
            .filter(|duration| *duration >= 0);
        message.dedup_key = Some(format!(
            "antigravity:{}:{}",
            metadata.conversation_id, step.index
        ));
        message.set_output_preview(step.output.and_then(content_preview_from_str));
        if awaiting_turn_start && step.is_model_response {
            message.is_turn_start = true;
            message.duration_ms = turn_started_at_ms
                .map(|started| timestamp - started)
                .filter(|duration| *duration > 0);
            message.set_content_preview(pending_preview.take());
            awaiting_turn_start = false;
        }
        messages.push(CachedMessage::from(message));
    })?;
    Ok(FileRead {
        value: messages,
        complete,
    })
}

/// Antigravity records no model key on its own title and summary requests. A
/// conversation is pinned to one model in practice, so fall back to that model
/// and only report `unknown` when the conversation used several.
fn resolve_model_id(step: &StepRecord<'_>, models: &HashMap<u64, String>) -> String {
    if let Some(model) = step.model_key.and_then(|key| models.get(&key)) {
        return model.clone();
    }
    let mut distinct = models.values().collect::<Vec<_>>();
    distinct.sort();
    distinct.dedup();
    match distinct.as_slice() {
        [model] => (*model).clone(),
        _ => "unknown".to_string(),
    }
}

fn provider_for_model(model_id: &str) -> &'static str {
    if model_id.to_ascii_lowercase().starts_with("claude") {
        "anthropic"
    } else {
        "google"
    }
}

#[cfg(test)]
mod tests;

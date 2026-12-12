mod parser;

#[cfg(test)]
mod lineage_tests;

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};

use chrono::NaiveDate;
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::parse_cache::{CachedMessage, ParseCache};
use crate::pricing::CodexPricing;
use crate::usage::{CostSource, ServiceTier, UnifiedMessage};

#[derive(Debug, Clone, Default)]
pub struct LocalParseOptions {
    pub home_dir: Option<String>,
    pub use_env_roots: bool,
    pub since: Option<String>,
    pub until: Option<String>,
}

/// Parse local Codex usage without consulting Tokscale code, directories, or
/// pricing state.
pub fn parse_local_codex_messages(
    options: LocalParseOptions,
    pricing: &CodexPricing,
) -> Result<Vec<UnifiedMessage>, String> {
    let paths = discover_codex_files(&options)?;
    let mut messages = Vec::new();
    let cache = ParseCache::open(options.home_dir.as_deref());

    let parsed_files = paths
        .par_iter()
        .map(|path| {
            let parse = || parser::parse_codex_file(path).map(CachedCodexFile::from);
            cache.as_ref().map_or_else(parse, |cache| cache.get_or_try_parse_when("codex", path, parse, |parsed| parsed.read_complete)).ok()
        })
        .collect::<Vec<_>>();
    let mut identities = Vec::new();
    let mut service_tier_snapshots_by_physical = HashMap::new();
    for (path, parsed_file) in paths.iter().zip(parsed_files) {
        let path_text = path.to_string_lossy().into_owned();
        if let Some(identity) = cached_session_identity(path, cache.as_ref()) {
            identities.push(identity);
        }
        let Some(parsed_file) = parsed_file else {
            continue;
        };
        if let Some(physical_id) = path.file_stem().and_then(|stem| stem.to_str()) {
            service_tier_snapshots_by_physical.insert(
                physical_id.to_string(),
                parsed_file.service_tier_snapshots,
            );
        }
        for message in parsed_file.messages {
            let mut message = UnifiedMessage::from(message);
            message.session_path = Some(path_text.clone());
            message.refresh_derived_fields();
            messages.push(message);
        }
    }

    retain_original_reports(&mut messages, &identities);
    assign_subagent_messages_to_root_sessions(
        &mut messages,
        identities,
        &service_tier_snapshots_by_physical,
    );
    for message in &mut messages {
        apply_pricing(message, pricing);
    }
    if let Some(since) = options.since.as_deref() {
        messages.retain(|message| message.date.as_str() >= since);
    }
    if let Some(until) = options.until.as_deref() {
        messages.retain(|message| message.date.as_str() <= until);
    }
    Ok(messages)
}

#[derive(Clone, Serialize, Deserialize)]
struct CachedCodexFile {
    messages: Vec<CachedMessage>,
    service_tier_snapshots: Vec<parser::ServiceTierSnapshot>,
    #[serde(skip)]
    read_complete: bool,
}

impl From<parser::ParsedCodexFile> for CachedCodexFile {
    fn from(value: parser::ParsedCodexFile) -> Self {
        Self {
            messages: value.messages.into_iter().map(CachedMessage::from).collect(),
            service_tier_snapshots: value.service_tier_snapshots,
            read_complete: value.read_complete,
        }
    }
}

fn apply_pricing(message: &mut UnifiedMessage, pricing: &CodexPricing) {
    message.cost = 0.0;
    message.token_costs = None;
    message.cost_source = CostSource::Unknown;
    if let Some(token_costs) = pricing.calculate_token_costs_with_service_tier(
        &message.model_id,
        Some(&message.provider_id),
        &message.tokens,
        message.service_tier,
    ) {
        message.cost = token_costs.total();
        message.token_costs = Some(token_costs);
        message.cost_source = CostSource::Estimated;
    }
}

fn discover_codex_files(options: &LocalParseOptions) -> Result<Vec<PathBuf>, String> {
    let home = options
        .home_dir
        .as_deref()
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(PathBuf::from))
        .or_else(|| std::env::var_os("USERPROFILE").map(PathBuf::from))
        .ok_or("could not resolve the home directory")?;
    let codex_home = if options.home_dir.is_none() && options.use_env_roots {
        std::env::var_os("CODEX_HOME")
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join(".codex"))
    } else {
        home.join(".codex")
    };

    let mut files = Vec::new();
    collect_jsonl_files(&codex_home.join("sessions"), &mut files);
    collect_jsonl_files(&codex_home.join("archived_sessions"), &mut files);
    if let Some(since) = options
        .since
        .as_deref()
        .and_then(|value| NaiveDate::parse_from_str(value, "%Y-%m-%d").ok())
    {
        files.retain(|path| file_may_overlap_since(path, &codex_home, since));
    }
    files.sort();
    files.dedup();
    Ok(files)
}

fn file_may_overlap_since(path: &Path, codex_home: &Path, since: NaiveDate) -> bool {
    let Some(start_date) = session_start_date_hint(path, codex_home) else {
        return true;
    };
    let Some(modified_date) = path
        .metadata()
        .and_then(|metadata| metadata.modified())
        .ok()
        .map(chrono::DateTime::<chrono::Local>::from)
        .map(|timestamp| timestamp.date_naive())
    else {
        return true;
    };

    // A session can remain active across date boundaries, and archived files
    // can be moved long after their filename date. Skip it only when both its
    // creation hint and its last filesystem update are outside the window.
    date_hints_may_overlap_since(start_date, modified_date, since)
}

fn date_hints_may_overlap_since(
    start_date: NaiveDate,
    modified_date: NaiveDate,
    since: NaiveDate,
) -> bool {
    start_date >= since || modified_date >= since
}

fn session_start_date_hint(path: &Path, codex_home: &Path) -> Option<NaiveDate> {
    if let Ok(relative) = path.strip_prefix(codex_home.join("sessions")) {
        let mut components = relative.components();
        let year = components.next()?.as_os_str().to_str()?;
        let month = components.next()?.as_os_str().to_str()?;
        let day = components.next()?.as_os_str().to_str()?;
        if let Ok(date) = NaiveDate::parse_from_str(&format!("{year}-{month}-{day}"), "%Y-%m-%d") {
            return Some(date);
        }
    }

    date_from_filename(path.file_name()?.to_str()?)
}

fn date_from_filename(filename: &str) -> Option<NaiveDate> {
    let bytes = filename.as_bytes();
    if bytes.len() < 10 {
        return None;
    }
    for start in 0..=bytes.len() - 10 {
        let candidate = &bytes[start..start + 10];
        if candidate[4] != b'-'
            || candidate[7] != b'-'
            || !candidate
                .iter()
                .enumerate()
                .all(|(index, byte)| matches!(index, 4 | 7) || byte.is_ascii_digit())
        {
            continue;
        }
        if let Ok(candidate) = std::str::from_utf8(candidate) {
            if let Ok(date) = NaiveDate::parse_from_str(candidate, "%Y-%m-%d") {
                return Some(date);
            }
        }
    }
    None
}

fn collect_jsonl_files(directory: &Path, files: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.filter_map(Result::ok) {
        let path = entry.path();
        let Ok(file_type) = entry.file_type() else {
            continue;
        };
        if file_type.is_dir() && !file_type.is_symlink() {
            collect_jsonl_files(&path, files);
        } else if file_type.is_file()
            && path.extension().and_then(|extension| extension.to_str()) == Some("jsonl")
        {
            files.push(path);
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CodexSessionIdentity {
    physical_id: String,
    upstream_id: String,
    subagent_parent_id: Option<String>,
    // User forks can replay old turns without belonging to the parent's UI group.
    user_fork_parent_id: Option<String>,
    started_at_ms: Option<i64>,
}

fn cached_session_identity(path: &Path, cache: Option<&ParseCache>) -> Option<CodexSessionIdentity> {
    let read = || read_codex_session_identity(path);
    cache.map_or_else(read, |cache| cache.get_or_try_parse("codex-identity", path, read)).ok().flatten()
}

pub(crate) fn cached_upstream_session_id(path: &Path, cache: Option<&ParseCache>) -> Option<String> {
    cached_session_identity(path, cache).map(|identity| identity.upstream_id)
}

fn read_codex_session_identity(path: &Path) -> Result<Option<CodexSessionIdentity>, String> {
    let reader = BufReader::new(fs::File::open(path).map_err(|error| error.to_string())?);
    for line in reader.lines().take(64) {
        let line = line.map_err(|error| error.to_string())?;
        let Ok(entry) = serde_json::from_str::<Value>(&line) else {
            continue;
        };
        if entry.get("type").and_then(Value::as_str) != Some("session_meta") {
            continue;
        }
        let Some(payload) = entry.get("payload") else { return Ok(None) };
        let started_at_ms = entry
            .get("timestamp")
            .or_else(|| payload.get("timestamp"))
            .and_then(codex_timestamp_ms);
        let Some(upstream_id) = payload.get("id").and_then(Value::as_str).filter(|id| !id.is_empty()) else { return Ok(None) };
        let structured_parent = payload
            .get("source")
            .and_then(|source| source.get("subagent"))
            .and_then(|subagent| subagent.get("thread_spawn"))
            .and_then(|spawn| spawn.get("parent_thread_id"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty());
        let fork = payload.get("forked_from_id").and_then(Value::as_str).filter(|id| !id.is_empty());
        let is_subagent = structured_parent.is_some()
            || payload.get("thread_source").and_then(Value::as_str) == Some("subagent");
        return Ok(Some(CodexSessionIdentity {
            physical_id: path
                .file_stem()
                .and_then(|stem| stem.to_str())
                .unwrap_or("unknown")
                .to_string(),
            upstream_id: upstream_id.to_string(),
            subagent_parent_id: structured_parent.or(fork.filter(|_| is_subagent)).map(str::to_owned),
            user_fork_parent_id: fork.filter(|_| !is_subagent).map(str::to_owned),
            started_at_ms,
        }));
    }
    Ok(None)
}

fn codex_timestamp_ms(value: &Value) -> Option<i64> {
    value.as_i64().or_else(|| {
        value
            .as_str()
            .and_then(|timestamp| chrono::DateTime::parse_from_rfc3339(timestamp).ok())
            .map(|timestamp| timestamp.timestamp_millis())
    })
}

/// Replayed turns may be present in any descendant, and a copy can sort before
/// the original. Prefer the shallowest owner without reordering other reports.
fn retain_original_reports(messages: &mut Vec<UnifiedMessage>, identities: &[CodexSessionIdentity]) {
    let parents = identities
        .iter()
        .filter_map(|id| {
            let parent = id.subagent_parent_id.as_deref().or(id.user_fork_parent_id.as_deref())?;
            Some((id.upstream_id.as_str(), parent))
        })
        .collect::<HashMap<_, _>>();
    let mut scopes = HashMap::new();
    let mut resolved = HashMap::new();
    let mut path = Vec::new();
    for id in identities {
        let lineage = resolve_lineage(&id.upstream_id, &parents, &mut resolved, &mut path);
        scopes.insert(
            id.physical_id.as_str(),
            (lineage.root.unwrap_or(&id.upstream_id), lineage.depth),
        );
    }
    let mut owners = HashMap::<_, (usize, usize)>::new();
    let mut keep = vec![true; messages.len()];
    for (index, message) in messages.iter().enumerate() {
        let Some(key) = message.dedup_key.as_deref() else {
            continue;
        };
        let (scope, depth) = scopes
            .get(message.session_id.as_str())
            .copied()
            .unwrap_or((&message.session_id, 0));
        owners.entry((scope, key))
            .and_modify(|owner| {
                if depth < owner.0 {
                    keep[owner.1] = false;
                    *owner = (depth, index);
                } else {
                    keep[index] = false;
                }
            })
            .or_insert((depth, index));
    }
    let mut decisions = keep.into_iter();
    messages.retain(|_| decisions.next().unwrap());
}

/// Resolve explicit Codex subagent lineage after replay filtering and global
/// deduplication. Adapted from tokscale-core's MIT-licensed implementation.
fn assign_subagent_messages_to_root_sessions(
    messages: &mut [UnifiedMessage],
    mut identities: Vec<CodexSessionIdentity>,
    service_tier_snapshots_by_physical: &HashMap<String, Vec<parser::ServiceTierSnapshot>>,
) {
    identities.sort_by(|left, right| left.physical_id.cmp(&right.physical_id));

    let upstream_by_physical = identities
        .iter()
        .map(|identity| (identity.physical_id.as_str(), identity.upstream_id.as_str()))
        .collect::<HashMap<_, _>>();
    let mut physical_by_upstream = HashMap::new();
    let mut parent_by_upstream = HashMap::new();

    for message in messages.iter() {
        if let Some((&physical_id, &upstream_id)) =
            upstream_by_physical.get_key_value(message.session_id.as_str())
        {
            physical_by_upstream
                .entry(upstream_id)
                .or_insert(physical_id);
        }
    }
    for identity in &identities {
        physical_by_upstream
            .entry(identity.upstream_id.as_str())
            .or_insert(identity.physical_id.as_str());
        if let Some(parent_id) = identity.subagent_parent_id.as_deref() {
            parent_by_upstream
                .entry(identity.upstream_id.as_str())
                .or_insert(parent_id);
        }
    }

    let mut root_by_physical = HashMap::new();
    let mut lineage_by_upstream = HashMap::new();
    let mut path = Vec::new();
    let mut ordered_subagents = Vec::new();
    for identity in &identities {
        let lineage = resolve_lineage(
            &identity.upstream_id,
            &parent_by_upstream,
            &mut lineage_by_upstream,
            &mut path,
        );
        if let Some(root) = lineage.root {
            let physical_id = physical_by_upstream.get(root).copied().unwrap_or(root);
            root_by_physical.insert(identity.physical_id.as_str(), physical_id);
        }
        if let Some(parent_id) = identity.subagent_parent_id.as_deref() {
            if let Some(&parent_physical_id) = physical_by_upstream.get(parent_id) {
                ordered_subagents.push((lineage.depth, identity, parent_physical_id));
            }
        }
    }
    inherit_standalone_subagent_service_tiers(
        messages,
        ordered_subagents,
        service_tier_snapshots_by_physical,
    );

    for message in messages {
        let physical_id = message.session_id.as_str();
        if let Some(upstream_id) = upstream_by_physical.get(physical_id) {
            message.is_subagent = parent_by_upstream.contains_key(upstream_id);
        }
        if let Some(&root_session_id) = root_by_physical.get(physical_id) {
            if physical_id != root_session_id {
                message.session_id.clear();
                message.session_id.push_str(root_session_id);
            }
        }
    }
}

#[derive(Clone, Copy)]
struct SessionLineage<'a> {
    depth: usize,
    root: Option<&'a str>,
}

enum LineageVisit<'a> {
    Visiting(usize),
    Resolved(SessionLineage<'a>),
}

fn resolve_lineage<'a>(
    upstream_id: &'a str,
    parent_by_upstream: &HashMap<&'a str, &'a str>,
    lineage_by_upstream: &mut HashMap<&'a str, LineageVisit<'a>>,
    path: &mut Vec<&'a str>,
) -> SessionLineage<'a> {
    let mut current = upstream_id;
    let mut lineage = loop {
        match lineage_by_upstream.get(current) {
            Some(LineageVisit::Resolved(lineage)) => break *lineage,
            Some(LineageVisit::Visiting(cycle_start)) => {
                // The legacy walk counts the cycle once and leaves its roots unresolved.
                let lineage = SessionLineage {
                    depth: path.len() - cycle_start,
                    root: None,
                };
                for session_id in path.drain(*cycle_start..) {
                    lineage_by_upstream.insert(session_id, LineageVisit::Resolved(lineage));
                }
                break lineage;
            }
            None => {}
        }

        let Some(&parent_id) = parent_by_upstream.get(current) else {
            let lineage = SessionLineage {
                depth: 0,
                root: Some(current),
            };
            lineage_by_upstream.insert(current, LineageVisit::Resolved(lineage));
            break lineage;
        };
        lineage_by_upstream.insert(current, LineageVisit::Visiting(path.len()));
        path.push(current);
        current = parent_id;
    };

    while let Some(session_id) = path.pop() {
        lineage.depth += 1;
        lineage_by_upstream.insert(session_id, LineageVisit::Resolved(lineage));
    }
    lineage
}

#[derive(Default)]
struct SessionMessages {
    indices: Vec<usize>,
    earliest_start_ms: Option<i64>,
    has_known_tier: bool,
}

impl SessionMessages {
    fn push(&mut self, index: usize, message: &UnifiedMessage) {
        self.indices.push(index);
        let start_ms = message
            .duration_ms
            .filter(|duration| *duration > 0)
            .map_or(message.timestamp, |duration| {
                message.timestamp.saturating_sub(duration)
            });
        self.earliest_start_ms = Some(
            self.earliest_start_ms
                .map_or(start_ms, |ms| ms.min(start_ms)),
        );
        self.has_known_tier |= message.service_tier != ServiceTier::Unknown;
    }
}

struct ServiceTierTimeline {
    events: Vec<(i64, ServiceTier)>,
    uniform_tier: Option<ServiceTier>,
}

impl ServiceTierTimeline {
    fn new(events: impl Iterator<Item = (i64, ServiceTier)>) -> Self {
        let mut events = events.collect::<Vec<_>>();
        let uniform_tier = events.first().and_then(|&(_, first)| {
            events
                .iter()
                .all(|&(_, tier)| tier == first)
                .then_some(first)
        });
        if uniform_tier.is_some() {
            return Self {
                events: Vec::new(),
                uniform_tier,
            };
        }
        // Keep the last source event at a tied timestamp, as max_by_key did.
        events.sort_by_key(|&(timestamp, _)| timestamp);
        Self {
            events,
            uniform_tier,
        }
    }

    fn tier_at(&self, timestamp_ms: i64) -> Option<ServiceTier> {
        let end = self
            .events
            .partition_point(|&(timestamp, _)| timestamp <= timestamp_ms);
        let tier = if end > 0 {
            Some(self.events[end - 1].1)
        } else {
            self.uniform_tier
        };
        tier.filter(|&tier| tier != ServiceTier::Unknown)
    }
}

/// Newer standalone subagent logs carry parent lineage but may omit their own
/// thread-settings event. Fill only all-unknown children from the parent's
/// exact tier at spawn time; an explicit child tier always remains authoritative.
fn inherit_standalone_subagent_service_tiers(
    messages: &mut [UnifiedMessage],
    mut ordered_subagents: Vec<(usize, &CodexSessionIdentity, &str)>,
    service_tier_snapshots_by_physical: &HashMap<String, Vec<parser::ServiceTierSnapshot>>,
) {
    if ordered_subagents.is_empty() {
        return;
    }
    ordered_subagents.sort_by(|(left_depth, left, _), (right_depth, right, _)| {
        left_depth
            .cmp(right_depth)
            .then_with(|| {
                left.started_at_ms
                    .unwrap_or(i64::MAX)
                    .cmp(&right.started_at_ms.unwrap_or(i64::MAX))
            })
            .then_with(|| left.physical_id.cmp(&right.physical_id))
    });

    let related_physical_ids = ordered_subagents
        .iter()
        .flat_map(|&(_, identity, parent)| [identity.physical_id.as_str(), parent])
        .collect::<HashSet<_>>();
    let mut messages_by_physical = HashMap::<_, SessionMessages>::new();
    for (index, message) in messages.iter().enumerate() {
        if let Some(&physical_id) = related_physical_ids.get(message.session_id.as_str()) {
            messages_by_physical
                .entry(physical_id)
                .or_default()
                .push(index, message);
        }
    }

    let mut parent_timelines = HashMap::new();
    for (_, identity, parent_id) in ordered_subagents {
        let Some(child) = messages_by_physical.get(identity.physical_id.as_str()) else {
            continue;
        };
        if child.has_known_tier {
            continue;
        }
        let Some(started_at_ms) = identity.started_at_ms.or(child.earliest_start_ms) else {
            continue;
        };

        let timeline = parent_timelines.entry(parent_id).or_insert_with(|| {
            if let Some(snapshots) = service_tier_snapshots_by_physical
                .get(parent_id)
                .filter(|snapshots| !snapshots.is_empty())
            {
                ServiceTierTimeline::new(
                    snapshots
                        .iter()
                        .map(|snapshot| (snapshot.timestamp_ms, snapshot.tier)),
                )
            } else {
                let parent_messages = messages_by_physical
                    .get(parent_id)
                    .into_iter()
                    .flat_map(|session| &session.indices)
                    .map(|&index| (messages[index].timestamp, messages[index].service_tier));
                ServiceTierTimeline::new(parent_messages)
            }
        });
        let Some(tier) = timeline.tier_at(started_at_ms) else {
            continue;
        };

        let child = messages_by_physical
            .get_mut(identity.physical_id.as_str())
            .unwrap();
        for &index in &child.indices {
            messages[index].service_tier = tier;
        }
        child.has_known_tier = true;
        // A later descendant may use this child's newly assigned message tiers.
        parent_timelines.remove(identity.physical_id.as_str());
    }
}

#[cfg(test)]
mod cache_tests {
    use super::*;
    use crate::pricing::FastPricingBasis;
    use std::io::Write;

    fn fixture(id: &str, parent: Option<&str>, day: &str) -> String {
        let source = parent.map(|id| serde_json::json!({"subagent":{"thread_spawn":{"parent_thread_id":id}}}));
        let mut lines = vec![serde_json::json!({"type":"session_meta","timestamp":format!("{day}T12:00:00Z"),"payload":{"id":id,"source":source}})];
        if parent.is_none() {
            lines.push(serde_json::json!({"type":"event_msg","timestamp":format!("{day}T12:00:00Z"),"payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"fast"}}}));
        }
        lines.extend([
            serde_json::json!({"type":"turn_context","timestamp":format!("{day}T12:00:01Z"),"payload":{"model":"gpt-5.6-sol","turn_id":format!("{id}-turn")}}),
            serde_json::json!({"type":"event_msg","timestamp":format!("{day}T12:00:01Z"),"payload":{"type":"task_started","turn_id":format!("{id}-turn")}}),
            serde_json::json!({"type":"event_msg","timestamp":format!("{day}T12:00:01Z"),"payload":{"type":"user_message","message":"bounded prompt preview"}}),
            serde_json::json!({"type":"event_msg","timestamp":format!("{day}T12:00:02Z"),"payload":{"type":"agent_message","message":"bounded answer preview"}}),
            token(day, if parent.is_some() { 30 } else { 10 }),
        ]);
        lines.into_iter().map(|line| line.to_string() + "\n").collect()
    }

    fn token(day: &str, input: i64) -> serde_json::Value {
        serde_json::json!({"type":"event_msg","timestamp":format!("{day}T12:00:03Z"),"payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":input,"output_tokens":2},"last_token_usage":{"input_tokens":10,"output_tokens":2}}}})
    }

    #[test]
    fn independent_turns_with_identical_usage_survive_replayed_turns_and_file_copies() {
        let home = tempfile::tempdir().unwrap();
        let directory = home.path().join(".codex/sessions");
        fs::create_dir_all(&directory).unwrap();
        let day = "2026-01-01";
        let report = |id: &str, parent| {
            let mut records = fixture(id, parent, day)
                .lines()
                .filter(|line| !line.contains("task_started") && !line.contains("token_count"))
                .map(str::to_owned)
                .collect::<Vec<_>>();
            records.push(token(day, 10).to_string());
            records.join("\n") + "\n"
        };
        let root = report("root", None);
        let child = report("child", Some("root"));
        for (name, contents) in [
            ("a-root", root),
            ("b-child", child.clone()),
            ("c-copy", child),
            ("d-sibling", report("sibling", Some("root"))),
            // Older forks can copy a turn without a second session_meta.
            ("e-replay", report("fork", Some("root")).replace("fork-turn", "root-turn")),
        ] {
            fs::write(directory.join(format!("{name}.jsonl")), contents).unwrap();
        }
        let options = LocalParseOptions {
            home_dir: home.path().to_str().map(str::to_owned),
            ..Default::default()
        };
        let read = || parse_local_codex_messages(options.clone(), &CodexPricing::bundled()).unwrap();
        let messages = read();
        assert_eq!(messages.len(), 3);
        assert_eq!(messages.iter().filter(|m| m.is_subagent).count(), 2);
        assert!(messages.iter().all(|m| m.session_id == "a-root"));
        assert_eq!(messages.iter().map(|m| m.tokens.total()).sum::<i64>(), 36);
        assert_eq!(read(), messages);
        // Both files now sort before their respective originals. A grandchild
        // can copy an ancestor's turn without copying its session header.
        fs::rename(directory.join("e-replay.jsonl"), directory.join("00-replay.jsonl")).unwrap();
        let grandchild = report("nested", Some("child")).replace("nested-turn", "child-turn");
        fs::write(directory.join("01-nested.jsonl"), grandchild).unwrap();
        assert_eq!(read(), messages);

        // A user fork replays the parent but owns its subsequent turns.
        let fork = serde_json::json!({"type":"session_meta","payload":{
            "id":"user-fork", "thread_source":"user", "forked_from_id":"child"
        }});
        let replay = report("child", Some("root"));
        let (_, replayed_turn) = replay.split_once('\n').unwrap();
        let new_turn = serde_json::json!({"type":"turn_context","payload":{
            "turn_id":"fresh", "model":"gpt-5.6-sol"
        }});
        fs::write(
            directory.join("02-user-fork.jsonl"),
            format!("{fork}\n{replayed_turn}{new_turn}\n{}\n", token(day, 20)),
        ).unwrap();
        let after = read();
        assert_eq!(after.len(), 4);
        let fork = after.iter().find(|m| m.session_id == "02-user-fork").unwrap();
        assert_eq!(fork.source_turn_id.as_deref(), Some("fresh"));
        assert!(!fork.is_subagent);
        assert_eq!(after.iter().filter(|m| m.is_subagent).count(), 2);
    }

    #[test]
    fn independent_incremental_reports_can_share_a_timestamp_and_model() {
        let home = tempfile::tempdir().unwrap();
        let directory = home.path().join(".codex/sessions");
        fs::create_dir_all(&directory).unwrap();
        for (name, id) in [("one", "a"), ("two", "b"), ("copy", "a")] {
            let body = [
                serde_json::json!({"type":"session_meta","payload":{"id":id}}),
                serde_json::json!({"type":"turn_context","payload":{"model":"gpt-5.6-sol"}}),
                serde_json::json!({"timestamp":"2026-01-01T12:00:03Z","type":"event_msg","payload":{
                    "type":"token_count","info":{"last_token_usage":{"input_tokens":10,"output_tokens":2}}
                }}),
            ].map(|line| line.to_string()).join("\n");
            fs::write(directory.join(format!("{name}.jsonl")), body).unwrap();
        }
        let options = LocalParseOptions {
            home_dir: home.path().to_str().map(str::to_owned),
            ..Default::default()
        };
        let messages = parse_local_codex_messages(options, &CodexPricing::bundled()).unwrap();
        assert_eq!(messages.len(), 2);
        assert_eq!(messages.iter().map(|m| m.tokens.total()).sum::<i64>(), 24);
    }

    #[test]
    fn cached_codex_preserves_turns_lineage_reprices_and_invalidates_file_changes() {
        let home = tempfile::tempdir().unwrap();
        let directory = home.path().join(".codex/sessions");
        fs::create_dir_all(&directory).unwrap();
        let root = directory.join("rollout-root.jsonl");
        let base = fixture("root", None, "2026-01-01");
        let appended = token("2026-01-02", 20).to_string();
        fs::write(&root, format!("{base}{}", &appended[..30])).unwrap();
        let options = LocalParseOptions { home_dir: home.path().to_str().map(str::to_string), ..Default::default() };
        let pricing = CodexPricing::bundled();
        let cold = parse_local_codex_messages(options.clone(), &pricing).unwrap();
        let warm = parse_local_codex_messages(options.clone(), &pricing).unwrap();
        assert_eq!(cold, warm);
        assert_eq!(cold.len(), 1);
        assert_eq!(cold[0].source_turn_id.as_deref(), Some("root-turn"));
        assert_eq!(cold[0].content_preview.as_deref(), Some("bounded prompt preview"));
        assert_eq!(cold[0].output_preview, None);

        fs::OpenOptions::new().append(true).open(&root).unwrap().write_all(format!("{}\n", &appended[30..]).as_bytes()).unwrap();
        let child = directory.join("rollout-child.jsonl");
        fs::write(&child, fixture("child", Some("root"), "2026-01-01").replace("T12:00:", "T12:01:")).unwrap();
        let changed = parse_local_codex_messages(options.clone(), &pricing).unwrap();
        assert_eq!(changed.len(), 3);
        assert_eq!(changed, parse_local_codex_messages(options.clone(), &pricing).unwrap());
        let child_message = changed.iter().find(|message| message.is_subagent).unwrap();
        assert_eq!(child_message.session_id, "rollout-root");
        assert_eq!(child_message.service_tier, ServiceTier::Fast);
        assert_eq!(child_message.output_preview.as_deref(), Some("bounded answer preview"));
        let repriced = parse_local_codex_messages(options.clone(), &CodexPricing::with_fast_pricing(FastPricingBasis::ChatGptSubscription)).unwrap();
        assert_ne!(repriced[0].cost, changed[0].cost);
        // Local parsers filter on the host's calendar before the snapshot applies
        // its selected statistics zone. UTC noon is tomorrow in UTC+12 through +14.
        let local_day = crate::StatisticsTimeZone::Local
            .date_at_ms(chrono::DateTime::parse_from_rfc3339("2026-01-02T12:00:03Z").unwrap().timestamp_millis())
            .unwrap()
            .to_string();
        let day_two = parse_local_codex_messages(LocalParseOptions { since: Some(local_day.clone()), until: Some(local_day), ..options.clone() }, &pricing).unwrap();
        assert_eq!(day_two.len(), 1);
        assert_eq!(day_two[0].tokens.input, 10);

        let replacement = directory.join("replacement.tmp");
        fs::write(&replacement, &base).unwrap();
        fs::rename(replacement, &root).unwrap();
        fs::remove_file(child).unwrap();
        assert_eq!(parse_local_codex_messages(options.clone(), &pricing).unwrap(), cold);
        fs::OpenOptions::new().append(true).open(&root).unwrap().write_all(b"{\"ignored\":\"\xe4").unwrap();
        assert_eq!(parse_local_codex_messages(options.clone(), &pricing).unwrap(), cold);
        let cache = ParseCache::open(options.home_dir.as_deref()).unwrap();
        assert!(cache.load::<CachedCodexFile>("codex", &root, &crate::parse_cache::Fingerprint::read(&root).unwrap()).is_none());
        fs::OpenOptions::new().append(true).open(&root).unwrap().write_all(b"\xb8\xad\"}\n").unwrap();
        assert_eq!(parse_local_codex_messages(options.clone(), &pricing).unwrap(), cold);
        fs::write(root, "").unwrap();
        assert!(parse_local_codex_messages(options, &pricing).unwrap().is_empty());
    }
}

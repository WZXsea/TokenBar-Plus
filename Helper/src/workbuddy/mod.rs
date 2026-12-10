//! Read-only WorkBuddy desktop transcript accounting.
use crate::parse_cache::ParseCache;
use crate::usage::{
    content_preview_from_str, normalize_workspace_key, workspace_label_from_key,
    StatisticsTimeZone, TokenBreakdown, UnifiedMessage,
};
use crate::{RequestDetail, SessionTitleMap};
use chrono::NaiveDate;
use serde::Serialize;
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, BufRead, BufReader};
use std::path::{Path, PathBuf};

pub const PLATFORM: &str = "workbuddy";

pub fn load_activity(
    home: Option<&str>,
    since: NaiveDate,
    until: NaiveDate,
) -> (Vec<UnifiedMessage>, SessionTitleMap) {
    let home_path = home
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(PathBuf::from));
    let config_dir = home
        .is_none()
        .then(|| {
            std::env::var("WORKBUDDY_CONFIG_DIR")
                .ok()
                .and_then(|value| {
                    let value = value.trim();
                    (!value.is_empty()).then(|| PathBuf::from(value))
                })
        })
        .flatten();
    let Some(root) = config_dir.or_else(|| home_path.map(|path| path.join(".workbuddy"))) else {
        return (Vec::new(), SessionTitleMap::new());
    };
    let mut paths = Vec::new();
    collect_paths(&root.join("projects"), since, &mut paths);
    paths.sort();

    let mut titles = SessionTitleMap::new();
    let mut messages = Vec::new();
    let mut seen = HashSet::new();
    let mut parents = HashMap::new();
    let cache = ParseCache::open(home);
    for path in paths {
        let scan = match &cache {
            Some(cache) => {
                cache.get_or_try_parse(PLATFORM, &path, || scan_transcript(&path, false))
            }
            None => scan_transcript(&path, false),
        };
        let Ok(scan) = scan else {
            continue;
        };
        parents.extend(scan.parents);
        titles.extend(
            scan.titles
                .into_iter()
                .map(|(session, title)| ((PLATFORM.to_owned(), session), title)),
        );
        messages.extend(scan.messages.into_iter().filter(|message| {
            StatisticsTimeZone::Utc
                .date_at_ms(message.timestamp)
                .is_some_and(|date| date >= since && date <= until)
                && seen.insert(message.dedup_key.clone())
        }));
    }
    for message in &mut messages {
        let mut lineage = HashSet::new();
        while let Some(parent) = parents.get(&message.session_id) {
            if !lineage.insert(message.session_id.clone()) {
                break;
            }
            message.is_subagent = true;
            message.session_id.clone_from(parent);
        }
    }
    (messages, titles)
}

fn collect_paths(directory: &Path, since: NaiveDate, paths: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_dir() && entry.file_name() != "tool-results" {
            collect_paths(&entry.path(), since, paths);
        } else if kind.is_file() && entry.path().extension().is_some_and(|ext| ext == "jsonl") {
            let modified = entry.metadata().and_then(|value| value.modified());
            if modified
                .is_ok_and(|time| chrono::DateTime::<chrono::Utc>::from(time).date_naive() < since)
            {
                continue;
            }
            paths.push(entry.path());
        }
    }
}

#[derive(Clone, Default, Serialize)]
struct Transcript {
    messages: Vec<UnifiedMessage>,
    titles: HashMap<String, String>,
    parents: HashMap<String, String>,
    #[serde(skip)]
    text: Vec<TextRecord>,
}

#[derive(Clone)]
struct TextRecord {
    turn: String,
    message_id: Option<String>,
    is_prompt: bool,
    text: String,
}

fn string<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value
        .get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.trim().is_empty())
}

fn count(value: &Value, keys: &[&str]) -> i64 {
    keys.iter()
        .filter_map(|key| value.get(key).and_then(Value::as_i64))
        .max()
        .unwrap_or(0)
        .max(0)
}

fn assistant_tokens(usage: &Value, output: i64, includes_message_usage: bool) -> TokenBreakdown {
    if !includes_message_usage {
        return TokenBreakdown {
            output,
            ..Default::default()
        };
    }
    // Raw and normalized aliases may coexist. Cache and thinking are
    // components of the reported prompt and completion totals.
    let cache_read = count(
        usage,
        &[
            "prompt_cache_hit_tokens",
            "cache_read_input_tokens",
            "cached_tokens",
        ],
    )
    .max(count(&usage["prompt_tokens_details"], &["cached_tokens"]));
    let cache_write = count(
        usage,
        &["cache_creation_input_tokens", "prompt_cache_write_tokens"],
    );
    let reported_input = count(usage, &["prompt_tokens"]);
    let total = count(usage, &["total_tokens"]);
    let completion = count(usage, &["completion_tokens"]);
    let with_cache = reported_input
        .saturating_add(cache_read)
        .saturating_add(cache_write);
    // Some upstream providers encode prompt tokens before adding cache. Use
    // the message total where available to distinguish that shape.
    let input = if total > 0
        && total.abs_diff(with_cache.saturating_add(completion))
            < total.abs_diff(reported_input.saturating_add(completion))
    {
        with_cache
    } else {
        reported_input
    };
    let cache_read = cache_read.min(input);
    let cache_write = cache_write.min(input - cache_read);
    let reasoning = count(usage, &["completion_thinking_tokens"])
        .max(count(
            &usage["completion_tokens_details"],
            &["reasoning_tokens"],
        ))
        .min(output);
    TokenBreakdown {
        input: input - cache_read - cache_write,
        output: output - reasoning,
        cache_read,
        cache_write,
        reasoning,
    }
}

fn visible_text(record: &Value, part_type: &str) -> Option<String> {
    let content = &record["content"];
    let text = match content.as_str() {
        Some(text) => text.to_owned(),
        None => content
            .as_array()?
            .iter()
            .filter(|part| string(part, "type") == Some(part_type))
            .filter_map(|part| string(part, "text"))
            .collect::<Vec<_>>()
            .join("\n"),
    };
    (!text.trim().is_empty()).then_some(text)
}

fn scan_transcript(path: &Path, full_text: bool) -> io::Result<Transcript> {
    let mut transcript = Transcript::default();
    let mut default_turn = String::new();
    let mut prompts = HashMap::new();
    let mut outputs = HashMap::new();
    let mut custom_titles = HashSet::new();
    // WorkBuddy stores a child transcript under <parent>/subagents/<child>.jsonl.
    let path_parent = path
        .parent()
        .filter(|directory| {
            directory
                .file_name()
                .is_some_and(|name| name == "subagents")
        })
        .and_then(Path::parent)
        .and_then(Path::file_name)
        .and_then(|name| name.to_str());

    let mut reader = BufReader::new(File::open(path)?);
    let mut line = Vec::new();
    while reader.read_until(b'\n', &mut line)? != 0 {
        let record = serde_json::from_slice::<Value>(&line);
        line.clear();
        let Ok(record) = record else {
            continue;
        };
        let Some(kind) = string(&record, "type") else {
            continue;
        };
        let Some(session) = string(&record, "sessionId").or_else(|| path.file_stem()?.to_str())
        else {
            continue;
        };
        if matches!(kind, "custom-title" | "ai-title") {
            let is_custom_title = kind == "custom-title";
            let field = if is_custom_title {
                "customTitle"
            } else {
                "aiTitle"
            };
            if let Some(title) = string(&record, field) {
                if is_custom_title || !custom_titles.contains(session) {
                    transcript
                        .titles
                        .insert(session.to_owned(), title.trim().to_owned());
                }
                if is_custom_title {
                    custom_titles.insert(session.to_owned());
                }
            }
            continue;
        }

        let provider = &record["providerData"];
        let meta = &record["_meta"];
        let parent = [provider, meta, &record]
            .into_iter()
            .find_map(|value| {
                string(value, "codebuddy.ai/parentSessionId")
                    .or_else(|| string(value, "parentSessionId"))
            })
            .or(path_parent)
            .filter(|parent| *parent != session);
        if let Some(parent) = parent {
            transcript
                .parents
                .insert(session.to_owned(), parent.to_owned());
        }
        let is_subagent = parent.is_some()
            || [provider, meta, &record].into_iter().any(|value| {
                value["codebuddy.ai/isSubAgent"].as_bool() == Some(true)
                    || value["isSubAgent"].as_bool() == Some(true)
            });
        let role = string(&record, "role");
        let is_prompt = kind == "message" && role == Some("user");
        let request_id = string(provider, "parentConversationRequestId")
            .or_else(|| string(meta, "codebuddy.ai/rootRequestId"))
            .or_else(|| string(provider, "conversationRequestId"));
        if is_prompt {
            if let Some(turn) = request_id.or_else(|| string(&record, "id")) {
                default_turn = turn.to_owned();
            }
        }
        let message_id = string(provider, "messageId");
        let turn = request_id
            .or_else(|| (!default_turn.is_empty()).then_some(default_turn.as_str()))
            .or(message_id);
        let Some(turn) = turn else { continue };

        if kind == "message" {
            let part_type = match role {
                Some("user") => Some("input_text"),
                Some("assistant") => Some("output_text"),
                _ => None,
            };
            if let Some(text) = part_type.and_then(|part| visible_text(&record, part)) {
                if full_text {
                    transcript.text.push(TextRecord {
                        turn: turn.to_owned(),
                        message_id: message_id.map(str::to_owned),
                        is_prompt,
                        text,
                    });
                } else if let Some(preview) = content_preview_from_str(&text) {
                    if is_prompt {
                        prompts.entry(turn.to_owned()).or_insert(preview);
                    } else if let Some(id) = message_id {
                        outputs.insert(id.to_owned(), preview);
                    }
                }
            }
        }

        let usage = &provider["rawUsage"];
        let Some(calls) = usage["model_calls"].as_array() else {
            continue;
        };
        let Some(message_id) = message_id else {
            continue;
        };
        let Some(timestamp) = record["timestamp"].as_i64() else {
            continue;
        };
        let successful = calls.iter().filter(|call| {
            string(call, "result") == Some("success") && call["attempt_no"].as_i64().is_some()
        });
        // Message-level prompt/cache counters attach to a single successful
        // attempt. Each attempt supplies its own output token count and timings.
        let accounted = successful
            .clone()
            .filter(|call| call["output_tokens"].as_i64() == usage["completion_tokens"].as_i64())
            .last()
            .or_else(|| successful.clone().last());
        let workspace = string(&record, "cwd").and_then(normalize_workspace_key);
        for call in successful {
            let Some(model) = string(call, "model").or_else(|| string(provider, "model")) else {
                continue;
            };
            let attempt = call["attempt_no"].as_i64().unwrap_or_default();
            let output = count(call, &["output_tokens"]);
            let mut message = UnifiedMessage::new_with_agent(
                PLATFORM,
                model,
                string(provider, "providerId").unwrap_or(PLATFORM),
                session,
                timestamp,
                assistant_tokens(
                    usage,
                    output,
                    accounted.is_some_and(|usage_call| std::ptr::eq(call, usage_call)),
                ),
                0.0,
                string(provider, "agent").map(str::to_owned),
            );
            message.physical_session_id = Some(session.to_owned());
            message.is_subagent = is_subagent;
            message.session_path = Some(path.to_string_lossy().into_owned());
            message.source_turn_id = Some(turn.to_owned());
            message.dedup_key = Some(format!("{PLATFORM}:{message_id}:{attempt}"));
            message.duration_ms = call["duration_ms"].as_i64().filter(|value| *value > 0);
            message.time_to_first_token_ms =
                call["time_to_first_token_ms"].as_i64().filter(|value| {
                    *value >= 0
                        && message
                            .duration_ms
                            .is_none_or(|duration| *value <= duration)
                });
            message.model_duration_ms = message
                .duration_ms
                .zip(message.time_to_first_token_ms)
                .map(|(duration, first_token)| duration - first_token)
                .filter(|value| *value > 0);
            message.set_workspace(
                workspace.clone(),
                workspace.as_deref().and_then(workspace_label_from_key),
            );
            message.set_content_preview(prompts.get(turn).cloned());
            message.set_output_preview(outputs.get(message_id).cloned());
            transcript.messages.push(message);
        }
    }
    Ok(transcript)
}

pub fn extract_request_detail(path: &Path, start: i64, end: i64) -> Result<RequestDetail, String> {
    if start > end {
        return Err("request start must not be after request end".into());
    }
    let transcript = scan_transcript(path, true).map_err(|error| error.to_string())?;
    let mut turns = HashSet::new();
    let mut message_ids = HashSet::new();
    let exact_match = |message: &UnifiedMessage| {
        message.timestamp == end
            && message
                .timestamp
                .saturating_sub(message.duration_ms.unwrap_or(0))
                == start
    };
    let physical_request = transcript.messages.iter().any(exact_match);
    for message in &transcript.messages {
        if (physical_request && exact_match(message))
            || (!physical_request && (start..=end).contains(&message.timestamp))
        {
            turns.extend(message.source_turn_id.as_deref());
            if let Some(key) = message.dedup_key.as_deref() {
                if let Some((message_id, _)) = key
                    .strip_prefix("workbuddy:")
                    .and_then(|key| key.rsplit_once(':'))
                {
                    message_ids.insert(message_id);
                }
            }
        }
    }
    let mut prompts = Vec::new();
    let mut outputs = Vec::new();
    for record in transcript.text {
        if record.is_prompt && turns.contains(record.turn.as_str()) {
            prompts.push(record.text);
        } else if !record.is_prompt
            && record
                .message_id
                .as_deref()
                .is_some_and(|id| message_ids.contains(id))
        {
            outputs.push(record.text);
        }
    }
    Ok(RequestDetail {
        prompt: (!prompts.is_empty()).then(|| prompts.join("\n\n")),
        output: (!outputs.is_empty()).then(|| outputs.join("\n\n")),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const TIME: i64 = 1_700_000_000_000;

    fn write_log(path: &Path, rows: &[Value]) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let jsonl = rows
            .iter()
            .map(Value::to_string)
            .collect::<Vec<_>>()
            .join("\n");
        fs::write(path, jsonl).unwrap();
    }

    #[test]
    fn mirrored_tool_calls_and_subagents_keep_individual_speed_samples() {
        let tmp = tempfile::tempdir().unwrap();
        let project = tmp.path().join(".workbuddy/projects/project");
        let root = project.join("root.jsonl");
        let child = project.join("root/subagents/child.jsonl");
        let usage = json!({
            "prompt_tokens": 50, "completion_tokens": 40, "total_tokens": 90,
            "prompt_cache_hit_tokens": 30, "cache_read_input_tokens": 30,
            "prompt_tokens_details": {"cached_tokens": 30},
            "completion_thinking_tokens": 12,
            "completion_tokens_details": {"reasoning_tokens": 12},
            "model_calls": [
                {"result":"error", "attempt_no":1, "model":"test", "duration_ms":500, "output_tokens":15},
                {"result":"success", "attempt_no":2, "model":"test",
                 "duration_ms":2500, "time_to_first_token_ms":500, "output_tokens":40}
            ]
        });
        let first_call = json!({
            "type":"function_call", "sessionId":"root", "timestamp":TIME + 3000,
            "providerData":{"messageId":"first", "traceId":"shared", "conversationRequestId":"turn",
            "rawUsage":usage}
        });
        let second_call = json!({
            "type":"message", "role":"assistant", "sessionId":"root", "timestamp":TIME + 4500,
            "content":[{"type":"output_text","text":"Answer"}],
            "providerData":{"messageId":"second", "traceId":"shared", "conversationRequestId":"turn",
            "rawUsage":usage}
        });
        let child_call = json!({
            "type":"function_call", "sessionId":"child", "timestamp":TIME + 4000,
            "providerData":{"messageId":"child-message", "traceId":"shared",
            "conversationRequestId":"child-turn", "parentConversationRequestId":"turn", "rawUsage":usage}
        });
        write_log(
            &root,
            &[
                json!({"type":"ai-title","aiTitle":"Generated title","sessionId":"root"}),
                json!({"type":"custom-title","customTitle":"Actual title","sessionId":"root"}),
                json!({"type":"message","role":"user","sessionId":"root","timestamp":TIME,
                "content":[{"type":"input_text","text":"Question"}],
                "providerData":{"conversationRequestId":"turn"}}),
                json!({"type":"message","role":"assistant","sessionId":"root","timestamp":TIME + 2999,
                "content":[{"type":"output_text","text":"Interim"}],
                "providerData":{"messageId":"first","conversationRequestId":"turn"}}),
                first_call.clone(),
                first_call,
                second_call,
            ],
        );
        write_log(&child, &[child_call.clone()]);
        // Tool output files can share the extension, but aren't transcripts.
        write_log(
            &project.join("root/tool-results/not-a-session.jsonl"),
            &[json!({
                "type":"message","sessionId":"wrong","timestamp":TIME + 6000,
                "providerData":{"messageId":"not-a-request","conversationRequestId":"wrong","rawUsage":usage}
            })],
        );

        let day = StatisticsTimeZone::Utc.date_at_ms(TIME).unwrap();
        let home = tmp.path().to_str();
        let (mut messages, titles) = load_activity(home, day, day);
        assert_eq!(messages.len(), 3);
        StatisticsTimeZone::Utc.normalize_message_dates(&mut messages);
        let snapshot = crate::build_snapshot_with_session_titles(
            messages,
            day,
            TIME + 7000,
            "UTC".into(),
            1,
            &titles,
            None,
        )
        .unwrap();
        let session = &snapshot.sessions[0];
        assert_eq!(snapshot.sessions.len(), 1);
        assert_eq!(session.id, "root");
        assert_eq!(session.title.as_deref(), Some("Actual title"));
        assert_eq!(session.requests.len(), 1);
        let contributions = &session.requests[0].contributions;
        assert_eq!(contributions.len(), 3);
        assert_eq!(
            contributions.iter().filter(|item| item.is_subagent).count(),
            1
        );
        assert!(contributions
            .iter()
            .all(|item| item.model_duration_ms == Some(2000)));
        assert!(contributions
            .iter()
            .all(|item| item.tokens.output == 28 && item.tokens.reasoning == 12));
        assert_eq!(snapshot.today.tokens.cache_read, 90);
        assert_eq!(
            snapshot.today.average_generation_tokens_per_second,
            Some(20.0)
        );
        let detail = extract_request_detail(&root, TIME, TIME + 6000).unwrap();
        assert_eq!(detail.prompt.as_deref(), Some("Question"));
        assert_eq!(detail.output.as_deref(), Some("Interim\n\nAnswer"));
        let detail = extract_request_detail(&root, TIME + 2000, TIME + 4500).unwrap();
        assert_eq!(detail.output.as_deref(), Some("Answer"));

        // The helper's warm parse also sees newly appended activity.
        let mut next_call = child_call;
        next_call["timestamp"] = json!(TIME + 8000);
        next_call["providerData"]["messageId"] = json!("child-later");
        use std::io::Write;
        let mut file = fs::OpenOptions::new().append(true).open(child).unwrap();
        writeln!(file, "\n{next_call}").unwrap();
        file.write_all(b"{\"content\":\"\xE4").unwrap();
        assert_eq!(load_activity(home, day, day).0.len(), 4);
        assert!(
            load_activity(home, day.succ_opt().unwrap(), day.succ_opt().unwrap())
                .0
                .is_empty()
        );
    }

    #[test]
    fn one_message_does_not_repeat_input_and_invalid_timing_has_no_speed() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("session.jsonl");
        write_log(
            &path,
            &[json!({
                "type":"function_call", "sessionId":"session", "timestamp":TIME,
                "providerData":{"messageId":"one", "conversationRequestId":"turn", "rawUsage":{
                    "prompt_tokens":100, "completion_tokens":12, "total_tokens":112,
                    "prompt_cache_hit_tokens":80, "completion_thinking_tokens":7,
                    "model_calls":[
                        {"result":"success", "attempt_no":1, "model":"test",
                         "duration_ms":2000, "time_to_first_token_ms":2000, "output_tokens":9},
                        {"result":"success", "attempt_no":2, "model":"test",
                         "duration_ms":1800, "output_tokens":12}
                    ]
                }}
            })],
        );
        let scan = scan_transcript(&path, false).unwrap();
        assert_eq!(scan.messages.len(), 2);
        assert_eq!(scan.messages[0].tokens.output, 9);
        assert_eq!(scan.messages[0].tokens.input, 0);
        assert_eq!(scan.messages[1].tokens.input, 20);
        assert_eq!(scan.messages[1].tokens.cache_read, 80);
        assert_eq!(scan.messages[1].tokens.reasoning, 7);
        assert!(scan
            .messages
            .iter()
            .all(|item| item.model_duration_ms.is_none()));
    }
}

use crate::{process, settings::Settings};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{collections::BTreeMap, path::PathBuf, process::Stdio, time::Duration};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

mod weekly_days;

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Window {
    pub used_percent: f64,
    #[serde(default = "usage_known_by_default")]
    pub usage_known: bool,
    pub window_minutes: Option<i64>,
    pub resets_at_ms: Option<i64>,
}

fn usage_known_by_default() -> bool {
    true
}
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Quota {
    pub session: Option<Window>,
    pub weekly: Option<Window>,
    pub updated_at_ms: i64,
    pub error: Option<String>,
    #[serde(default)]
    pub available_reset_credits: Option<i64>,
    #[serde(default)]
    pub plan_type: Option<String>,
    #[serde(default)]
    pub reset_credits: Option<ResetCredits>,
    #[serde(default)]
    pub weekly_day_segments: Vec<weekly_days::DaySegment>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) weekly_day_tracking: Option<weekly_days::Tracking>,
}
pub type Quotas = BTreeMap<String, Quota>;
pub const PROVIDERS: [&str; 4] = ["codex", "claude", "grok", "antigravity"];

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResetCredit {
    pub status: String,
    pub expires_at_ms: Option<i64>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ResetCredits {
    pub available_count: i64,
    pub next_expires_at_ms: Option<i64>,
    pub credits: Vec<ResetCredit>,
    pub server_available_count: Option<i64>,
}

fn number(value: &Value) -> Option<f64> {
    value
        .as_f64()
        .or_else(|| value.as_str()?.parse().ok())
        .filter(|v| v.is_finite())
}
fn date(value: &Value) -> Option<i64> {
    chrono::DateTime::parse_from_rfc3339(value.as_str()?)
        .ok()
        .map(|v| v.timestamp_millis())
}
fn field<'a>(value: &'a Value, keys: &[&str]) -> Option<&'a Value> {
    keys.iter()
        .filter_map(|key| value.get(key))
        .find(|value| !value.is_null())
}

fn plan_text(value: &Value) -> Option<String> {
    let text = value.as_str()?;
    let text: String = text
        .split(|character: char| character.is_whitespace() || character.is_control())
        .filter(|part| !part.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(80)
        .collect();
    (!text.is_empty()).then_some(text)
}

fn codex_window(value: &Value) -> Option<Window> {
    Some(Window {
        used_percent: number(
            value
                .get("usedPercent")
                .or_else(|| value.get("used_percent"))?,
        )?
        .clamp(0.0, 100.0),
        usage_known: true,
        window_minutes: value
            .get("windowDurationMins")
            .or_else(|| value.get("windowDurationMinutes"))
            .or_else(|| value.get("window_duration_mins"))
            .or_else(|| value.get("window_minutes"))
            .and_then(number)
            .or_else(|| number(&value["limit_window_seconds"]).map(|seconds| seconds / 60.0))
            .map(|v| v as i64),
        resets_at_ms: value
            .get("resetsAt")
            .or_else(|| value.get("resets_at"))
            .or_else(|| value.get("reset_at"))
            .and_then(number)
            .map(|v| (v * 1000.0) as i64),
    })
}
pub fn parse_codex(result: &Value) -> Result<Quota, String> {
    let limits = field(result, &["rateLimitsByLimitId", "rate_limits_by_limit_id"])
        .and_then(|v| v.get("codex"))
        .or_else(|| field(result, &["rateLimits", "rate_limit", "rate_limits"]))
        .ok_or("Codex 未返回额度。")?;
    let updated_at_ms = chrono::Utc::now().timestamp_millis();
    let credits_value = field(
        result,
        &["rateLimitResetCredits", "rate_limit_reset_credits"],
    );
    let reset_credits = credits_value
        .and_then(|value| parse_reset_credits(value, updated_at_ms, ResetCreditFeed::AppServer));
    let mut quota = Quota {
        updated_at_ms,
        available_reset_credits: reset_credits
            .as_ref()
            .map(|credits| credits.available_count)
            .or_else(|| credits_value.and_then(reset_count)),
        reset_credits,
        plan_type: [
            Some(limits),
            field(result, &["rateLimits", "rate_limits"]),
            Some(result),
        ]
        .into_iter()
        .flatten()
        .filter_map(|value| field(value, &["planType", "plan_type"]))
        .find_map(plan_text),
        ..Default::default()
    };
    let mut primary = field(limits, &["primary", "primary_window"]).and_then(codex_window);
    let mut secondary = field(limits, &["secondary", "secondary_window"]).and_then(codex_window);
    for candidate in [&mut primary, &mut secondary] {
        let window = match candidate.as_ref().and_then(|window| window.window_minutes) {
            Some(10_080) => &mut quota.weekly,
            Some(300) => &mut quota.session,
            _ => continue,
        };
        if let Some(defined) = candidate.take() {
            window.get_or_insert(defined);
        }
    }
    if quota.session.is_none() {
        quota.session = primary.take();
    }
    if quota.weekly.is_none() {
        quota.weekly = secondary.take().or(primary);
    }
    if quota.session.is_none() {
        quota.session = secondary;
    }
    if quota.session.is_none() && quota.weekly.is_none() {
        return Err("当前 Codex 账户未提供额度窗口。".into());
    }
    Ok(quota)
}

fn reset_count(value: &Value) -> Option<i64> {
    field(value, &["availableCount", "available_count"])?
        .as_i64()
        .filter(|&count| count >= 0)
}

enum ResetCreditFeed {
    AppServer,
    AccountHistory,
}

fn parse_reset_credits(value: &Value, now: i64, source: ResetCreditFeed) -> Option<ResetCredits> {
    let server_available_count = reset_count(value)?;
    let credits = value
        .get("credits")?
        .as_array()?
        .iter()
        .map(|record| {
            let status = plan_text(record.get("status")?)?;
            let expires_at_ms = match field(record, &["expiresAt", "expires_at"]) {
                Some(expiration) => Some(
                    expiration
                        .as_i64()
                        .and_then(|seconds| seconds.checked_mul(1000))
                        .or_else(|| date(expiration))?,
                ),
                None => None,
            };
            Some(ResetCredit {
                status,
                expires_at_ms,
            })
        })
        .collect::<Option<Vec<_>>>()?;
    let available = credits.iter().filter(|credit| {
        credit.status == "available" && credit.expires_at_ms.is_none_or(|end| end > now)
    });
    Some(ResetCredits {
        // The app-server list can be capped independently from its available count.
        available_count: match source {
            ResetCreditFeed::AppServer => server_available_count,
            ResetCreditFeed::AccountHistory => available.clone().count() as i64,
        },
        next_expires_at_ms: available.filter_map(|credit| credit.expires_at_ms).min(),
        credits,
        server_available_count: Some(server_available_count),
    })
}

pub fn codex_binary(settings: &Settings) -> Option<PathBuf> {
    if !settings.codex_binary.is_empty() {
        return Some(PathBuf::from(&settings.codex_binary));
    }
    if let Some(path) = std::env::var_os("CODEX_CLI_PATH")
        .map(PathBuf::from)
        .filter(|p| p.is_file())
    {
        return Some(path);
    }
    let mut paths: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    if let Some(appdata) = std::env::var_os("APPDATA") {
        paths.push(PathBuf::from(appdata).join("npm"));
    }
    for parent in paths {
        for path in [
            parent.join("codex.exe"),
            parent.join("node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/codex/codex.exe"),
            parent.join("node_modules/@openai/codex/vendor/x86_64-pc-windows-msvc/codex/codex.exe"),
        ] { if path.is_file() { return Some(path); } }
    }
    if let Some(local) = std::env::var_os("LOCALAPPDATA") {
        let root = PathBuf::from(local).join("OpenAI/Codex/bin");
        let mut candidates: Vec<_> = std::fs::read_dir(root)
            .ok()?
            .flatten()
            .map(|entry| entry.path().join("codex.exe"))
            .filter(|p| p.is_file())
            .collect();
        candidates.sort_by_key(|p| std::fs::metadata(p).and_then(|m| m.modified()).ok());
        return candidates.pop();
    }
    None
}

async fn codex_limits(settings: &Settings) -> Result<Quota, String> {
    let path = codex_binary(settings).ok_or("未找到 Codex；可在设置中指定 codex.exe。")?;
    let mut command = process::command(&path, settings);
    command
        .args(["-s", "read-only", "app-server"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped());
    let mut child = command.spawn().map_err(|_| "Codex app-server 启动失败。")?;
    let mut stdin = child.stdin.take().ok_or("Codex 输入不可用。")?;
    let stdout = child.stdout.take().ok_or("Codex 输出不可用。")?;
    let result = tokio::time::timeout(Duration::from_secs(20), async {
        let mut reader = BufReader::new(stdout);
        stdin.write_all(concat!("{\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"tokenbar\",\"version\":\"", env!("CARGO_PKG_VERSION"), "\"}}}\n").as_bytes())
            .await.map_err(|_| "Codex 初始化失败。")?;
        let mut initialized = false;
        loop {
            let mut line = String::new();
            // app-server is a local trusted executable, but bound its protocol output.
            let read = (&mut reader).take(1024 * 1024).read_line(&mut line).await.map_err(|_| "Codex 连接中断。")?;
            if read == 0 || line.len() >= 1024 * 1024 { return Err("Codex 返回了无效的响应。".into()); }
            let Ok(value) = serde_json::from_str::<Value>(&line) else { continue; };
            let id = value["id"].as_i64();
            if (id == Some(1) || id == Some(2)) && value.get("error").is_some() {
                if id == Some(2) {
                    if let Some(quota) = codex_error_quota(&value["error"]) { return Ok(quota); }
                }
                return Err("Codex 额度查询失败，请确认已登录并稍后重试。".into());
            }
            if id == Some(1) && !initialized {
                initialized = true;
                stdin.write_all(b"{\"method\":\"initialized\"}\n{\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":null}\n")
                    .await.map_err(|_| "Codex 请求发送失败。")?;
            } else if id == Some(2) { return parse_codex(&value["result"]); }
        }
    }).await.map_err(|_| "Codex 额度查询超时。".to_string()).and_then(|v| v);
    drop(stdin);
    let _ = child.kill().await;
    let _ = child.wait().await;
    result
}

fn codex_error_quota(error: &Value) -> Option<Quota> {
    let (_, suffix) = error.get("message")?.as_str()?.split_once("body=")?;
    let body = &suffix[suffix.find('{')?..];
    let decoded = serde_json::Deserializer::from_str(body)
        .into_iter::<Value>()
        .next()?
        .ok()?;
    parse_codex(&decoded).ok()
}

async fn codex_reset_credits(settings: &Settings) -> Option<ResetCredits> {
    let json = tokio::fs::File::open(settings.root("codex").join("auth.json"))
        .await
        .ok()?;
    let mut bytes = Vec::new();
    json.take(256 * 1024).read_to_end(&mut bytes).await.ok()?;
    let auth: Value = serde_json::from_slice(&bytes).ok()?;
    let now = chrono::Utc::now().timestamp_millis();
    let last_refresh = field(&auth, &["last_refresh", "lastRefresh"]).and_then(date)?;
    if !(now - 8 * 86_400_000..=now + 300_000).contains(&last_refresh) {
        return None;
    }
    let tokens = auth.get("tokens")?;
    field(tokens, &["refresh_token", "refreshToken"])?
        .as_str()
        .filter(|value| !value.is_empty())?;
    let token = field(tokens, &["access_token", "accessToken"])?
        .as_str()
        .filter(|value| !value.is_empty())?;
    // Keep the OAuth credential confined to the official ChatGPT endpoint.
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(5))
        .https_only(true)
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .ok()?;
    let mut request = client
        .get("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")
        .bearer_auth(token)
        .header("User-Agent", "TokenBar")
        .header("Accept", "application/json")
        .header("OpenAI-Beta", "codex-1")
        .header("originator", "Codex Desktop");
    if let Some(account_id) = field(tokens, &["account_id", "accountId"])
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty())
    {
        request = request.header("ChatGPT-Account-ID", account_id);
    }
    let mut response = request.send().await.ok()?.error_for_status().ok()?;
    if !response.status().is_success() {
        return None;
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.ok()? {
        if body.len() + chunk.len() > 512 * 1024 {
            return None;
        }
        body.extend_from_slice(&chunk);
    }
    parse_reset_credits(
        &serde_json::from_slice(&body).ok()?,
        chrono::Utc::now().timestamp_millis(),
        ResetCreditFeed::AccountHistory,
    )
}

async fn codex(settings: &Settings) -> Result<Quota, String> {
    let mut quota = codex_limits(settings).await?;
    if quota.reset_credits.is_none() {
        if let Some(mut credits) = codex_reset_credits(settings).await {
            if let Some(known_count) = quota.available_reset_credits {
                if credits.server_available_count != Some(known_count) {
                    return Ok(quota);
                }
                credits.available_count = known_count;
            }
            quota.available_reset_credits = Some(credits.available_count);
            quota.reset_credits = Some(credits);
        }
    }
    Ok(quota)
}

async fn claude(settings: &Settings) -> Result<Quota, String> {
    let bytes = tokio::fs::read(settings.root("claude").join(".credentials.json"))
        .await
        .map_err(|_| "未找到 Claude Code 登录信息。请先运行 claude 登录。")?;
    let credentials: Value =
        serde_json::from_slice(&bytes).map_err(|_| "Claude Code 登录信息无效。")?;
    let token = credentials["claudeAiOauth"]["accessToken"]
        .as_str()
        .filter(|v| !v.is_empty())
        .ok_or("Claude Code 未提供 OAuth 凭据。")?;
    let response = reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|_| "无法初始化额度请求。")?
        .get("https://api.anthropic.com/api/oauth/usage")
        .bearer_auth(token)
        .header("anthropic-beta", "oauth-2025-04-20")
        .send()
        .await
        .map_err(|_| "Claude 额度请求未完成，请检查网络。")?;
    if !response.status().is_success() {
        return Err(format!(
            "Claude 额度查询失败（HTTP {}）。",
            response.status().as_u16()
        ));
    }
    let payload: Value = response.json().await.map_err(|_| "Claude 额度响应无效。")?;
    let mut quota = parse_claude(&payload)?;
    if quota.plan_type.is_none() {
        quota.plan_type = field(
            &credentials["claudeAiOauth"],
            &["subscriptionType", "subscription_type"],
        )
        .and_then(plan_text);
    }
    Ok(quota)
}
fn parse_claude(payload: &Value) -> Result<Quota, String> {
    let window = |key: &str, minutes| {
        let value = payload.get(key)?;
        Some(Window {
            used_percent: number(&value["utilization"])?.clamp(0.0, 100.0),
            usage_known: true,
            window_minutes: Some(minutes),
            resets_at_ms: date(&value["resets_at"]),
        })
    };
    let quota = Quota {
        session: window("five_hour", 300),
        weekly: window("seven_day", 10080),
        updated_at_ms: chrono::Utc::now().timestamp_millis(),
        plan_type: field(payload, &["plan_type", "planType", "subscription_type"])
            .and_then(plan_text),
        ..Default::default()
    };
    if quota.session.is_none() && quota.weekly.is_none() {
        return Err("Claude 未返回额度窗口。".into());
    }
    Ok(quota)
}

async fn grok(settings: &Settings) -> Result<Quota, String> {
    use tokio::io::{AsyncReadExt, AsyncSeekExt};
    let mut file = tokio::fs::File::open(settings.root("grok").join("logs/unified.jsonl"))
        .await
        .map_err(|_| "未找到 Grok 用量日志，请在 Grok Build 中运行 /usage。")?;
    // Read the tail only; the unified log can be large.
    let length = file
        .metadata()
        .await
        .map_err(|_| "无法读取 Grok 日志。")?
        .len();
    file.seek(std::io::SeekFrom::Start(
        length.saturating_sub(4 * 1024 * 1024),
    ))
    .await
    .map_err(|_| "无法读取 Grok 日志。")?;
    let mut bytes = Vec::new();
    file.read_to_end(&mut bytes)
        .await
        .map_err(|_| "无法读取 Grok 日志。")?;
    let records = bytes
        .split(|b| *b == b'\n')
        .rev()
        .filter_map(|line| serde_json::from_slice::<Value>(line).ok());
    parse_grok(records, chrono::Utc::now().timestamp_millis())
}
fn grok_reset(config: &Value) -> Option<i64> {
    date(&config["currentPeriod"]["end"]).or_else(|| date(&config["billingPeriodEnd"]))
}

fn grok_usage(config: &Value) -> Option<f64> {
    number(&config["creditUsagePercent"])
        .or_else(|| {
            let limit = number(&config["monthlyLimit"]["val"])?;
            (limit > 0.0).then_some(())?;
            Some(number(&config["used"]["val"])? / limit * 100.0)
        })
        .filter(|value| value.is_finite())
        .map(|value| value.clamp(0.0, 100.0))
}

fn parse_grok(records: impl IntoIterator<Item = Value>, now: i64) -> Result<Quota, String> {
    let mut records = records.into_iter().filter(|record| {
        record["msg"] == "billing: fetched credits config" && record["ctx"]["config"].is_object()
    });
    let record = records
        .next()
        .ok_or("Grok 日志中没有近期额度，请运行 /usage。")?;
    let config = &record["ctx"]["config"];
    let end = grok_reset(config);
    let mut used = grok_usage(config);
    if let Some(end) = end.filter(|_| used.is_none()) {
        for earlier in records {
            let config = &earlier["ctx"]["config"];
            let Some(reset) = grok_reset(config) else {
                continue;
            };
            if reset.abs_diff(end) > 1000 {
                break;
            }
            used = grok_usage(config);
            if used.is_some() {
                break;
            }
        }
    }
    if used.is_none() && end.is_none() {
        return Err("Grok 额度数据无效。".into());
    }
    let period = &config["currentPeriod"];
    let minutes = date(&period["end"])
        .zip(date(&period["start"]))
        .filter(|(end, start)| end > start)
        .map(|(end, start)| ((end - start) as f64 / 60_000.0).round() as i64)
        .or_else(|| {
            period["type"]
                .as_str()
                .filter(|kind| kind.to_ascii_lowercase().contains("weekly"))
                .map(|_| 10_080)
        });
    Ok(Quota {
        session: None,
        weekly: Some(Window {
            used_percent: used.unwrap_or_default(),
            usage_known: used.is_some(),
            window_minutes: minutes,
            resets_at_ms: end,
        }),
        updated_at_ms: date(&record["ts"]).unwrap_or(now),
        ..Default::default()
    })
}

fn extract_csrf_token(content: &str) -> Option<String> {
    let mut last = None;
    for line in content.lines() {
        if let Some(pos) = line.rfind("--csrf_token ") {
            let rest = &line[pos + "--csrf_token ".len()..];
            let token: String = rest
                .chars()
                .take_while(|c| c.is_ascii_hexdigit() || *c == '-')
                .collect();
            if token.len() == 36 {
                last = Some(token);
            }
        }
    }
    last
}

fn extract_http_port(content: &str) -> Option<u16> {
    let prefix = "listening on random port at ";
    let mut last = None;
    for line in content.lines() {
        if let Some(pos) = line.find(prefix) {
            let rest = &line[pos + prefix.len()..];
            if let Some(space_pos) = rest.find(" for HTTP") {
                let port_str = &rest[..space_pos];
                if let Ok(port) = port_str.trim().parse::<u16>() {
                    if port > 0 {
                        last = Some(port);
                    }
                }
            }
        }
    }
    last
}

fn parse_antigravity(payload: &Value) -> Result<Quota, String> {
    let groups = payload
        .get("response")
        .and_then(|r| r.get("groups"))
        .and_then(|g| g.as_array())
        .ok_or("Antigravity 返回了无法解析的额度数据。")?;

    let lowest_fraction = |group: &Value| -> f64 {
        group
            .get("buckets")
            .and_then(|b| b.as_array())
            .map(|buckets| {
                buckets
                    .iter()
                    .filter_map(|b| number(&b["remainingFraction"]))
                    .fold(1.0, f64::min)
            })
            .unwrap_or(1.0)
    };

    let most_constrained = groups
        .iter()
        .filter(|g| {
            g.get("buckets")
                .and_then(|b| b.as_array())
                .is_some_and(|b| !b.is_empty())
        })
        .min_by(|a, b| {
            lowest_fraction(a)
                .partial_cmp(&lowest_fraction(b))
                .unwrap_or(std::cmp::Ordering::Equal)
        })
        .ok_or("Antigravity 未提供额度资源池。")?;

    let window = |window_name: &str, minutes: i64| -> Option<Window> {
        let bucket = most_constrained
            .get("buckets")?
            .as_array()?
            .iter()
            .find(|b| b.get("window").and_then(|w| w.as_str()) == Some(window_name))?;
        let remaining = number(&bucket["remainingFraction"])?.clamp(0.0, 1.0);
        Some(Window {
            used_percent: (1.0 - remaining) * 100.0,
            usage_known: true,
            window_minutes: Some(minutes),
            resets_at_ms: date(&bucket["resetTime"]),
        })
    };

    let quota = Quota {
        session: window("5h", 300),
        weekly: window("weekly", 10080),
        updated_at_ms: chrono::Utc::now().timestamp_millis(),
        plan_type: plan_text(&payload["userStatus"]["userTier"]["name"]),
        ..Default::default()
    };
    if quota.session.is_none() && quota.weekly.is_none() {
        return Err("Antigravity 未返回额度窗口。".into());
    }
    Ok(quota)
}

async fn antigravity(_settings: &Settings) -> Result<Quota, String> {
    let log_dir = std::env::var_os("ANTIGRAVITY_LOG_DIR")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("APPDATA")
                .filter(|v| !v.is_empty())
                .map(|p| PathBuf::from(p).join("Antigravity").join("logs"))
        })
        .unwrap_or_else(|| {
            crate::settings::user_home()
                .join("AppData")
                .join("Roaming")
                .join("Antigravity")
                .join("logs")
        });

    let main_log_bytes = tokio::fs::read(log_dir.join("main.log"))
        .await
        .map_err(|_| "未找到 Antigravity 本地日志，请先启动一次 Antigravity。")?;
    let server_log_bytes = tokio::fs::read(log_dir.join("language_server.log"))
        .await
        .map_err(|_| "未找到 Antigravity 本地日志，请先启动一次 Antigravity。")?;

    let main_log = String::from_utf8_lossy(&main_log_bytes);
    let server_log = String::from_utf8_lossy(&server_log_bytes);

    let token = extract_csrf_token(&main_log)
        .ok_or("Antigravity 本地服务未运行，请打开 Antigravity 以刷新额度。")?;
    let port = extract_http_port(&server_log)
        .ok_or("Antigravity 本地服务未运行，请打开 Antigravity 以刷新额度。")?;

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(10))
        .redirect(reqwest::redirect::Policy::none())
        .no_proxy()
        .build()
        .map_err(|_| "无法初始化额度请求。")?;
    let request = |method| {
        client
            .post(format!(
                "http://127.0.0.1:{port}/exa.language_server_pb.LanguageServerService/{method}"
            ))
            .header("Content-Type", "application/json")
            .header("x-codeium-csrf-token", &token)
            .body("{}")
    };
    let response = request("RetrieveUserQuotaSummary")
        .send()
        .await
        .map_err(|_| "Antigravity 本地服务未运行，请打开 Antigravity 以刷新额度。")?;

    if !response.status().is_success() {
        return Err(format!(
            "Antigravity 额度查询失败（HTTP {}）。",
            response.status().as_u16()
        ));
    }
    let payload: Value = response
        .json()
        .await
        .map_err(|_| "Antigravity 额度响应无效。")?;
    let mut quota = parse_antigravity(&payload)?;
    if quota.plan_type.is_none() {
        if let Ok(response) = request("GetUserStatus")
            .timeout(Duration::from_secs(2))
            .send()
            .await
        {
            if response.status().is_success() {
                if let Ok(status) = response.json::<Value>().await {
                    quota.plan_type = plan_text(&status["userStatus"]["userTier"]["name"]);
                }
            }
        }
    }
    Ok(quota)
}

pub async fn fetch_platform(
    platform: &str,
    settings: &Settings,
    previous: Option<&Quota>,
) -> Quota {
    let result = if !settings.shows(platform) {
        Err("已隐藏".into())
    } else {
        match platform {
            "codex" => codex(settings).await,
            "claude" => claude(settings).await,
            "grok" => grok(settings).await,
            "antigravity" => antigravity(settings).await,
            _ => Err("此来源未提供额度查询。".into()),
        }
    };
    let now = chrono::Utc::now().timestamp_millis();
    let zone = settings.statistics_time_zone;
    match result {
        Ok(mut quota) => {
            weekly_days::record(&mut quota, previous, zone, now);
            quota
        }
        Err(error) => {
            let mut old = previous.cloned().unwrap_or_default();
            old.error = Some(error);
            weekly_days::discard_stale(&mut old, zone, now);
            old
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn codex_uses_window_duration_and_does_not_mix_limit_buckets() {
        let value = json!({"rateLimitsByLimitId": {"codex": {
            "primary": {"usedPercent": 20, "windowDurationMins": 10080, "resetsAt": 1000},
            "secondary": {"usedPercent": 30, "windowDurationMins": 300}
        }, "review": {"primary": {"usedPercent": 99}}}});
        let quota = parse_codex(&value).unwrap();
        assert_eq!(quota.weekly.unwrap().resets_at_ms, Some(1000000));
        assert_eq!(quota.session.unwrap().used_percent, 30.0);
    }

    #[test]
    fn codex_uses_explicit_plan_and_preserves_the_server_count_when_rows_are_capped() {
        let value = json!({
            "rateLimitsByLimitId": {"codex": {"planType": "plus", "primary": {"usedPercent": 25}}},
            "rateLimitResetCredits": {"availableCount": 4,
                "credits": [{"status": "available", "expiresAt": 4_000_000_000_i64}]}
        });
        let quota = parse_codex(&value).unwrap();
        assert_eq!(quota.plan_type.as_deref(), Some("plus"));
        assert_eq!(quota.available_reset_credits, Some(4));
        let credits = quota.reset_credits.unwrap();
        assert_eq!(credits.available_count, 4);
        assert_eq!(credits.next_expires_at_ms, Some(4_000_000_000_000));
        assert_eq!(credits.credits.len(), 1);

        let value = json!({ "rateLimits": {"primary": {"usedPercent": 25}},
            "rateLimitResetCredits": {"availableCount": 0, "credits": null} });
        let quota = parse_codex(&value).unwrap();
        assert_eq!(quota.available_reset_credits, Some(0));
        assert!(quota.reset_credits.is_none() && quota.plan_type.is_none());
    }

    #[test]
    fn codex_can_recover_the_reported_plan_from_a_usage_error_body() {
        let error = json!({"message": "decode error; body={\"plan_type\":\"pro\",\"rate_limit\":{\"primary_window\":{\"used_percent\":35,\"limit_window_seconds\":604800}}} trailing text"});
        let quota = codex_error_quota(&error).unwrap();
        assert_eq!(quota.plan_type.as_deref(), Some("pro"));
        assert_eq!(quota.weekly.unwrap().used_percent, 35.0);
    }

    #[test]
    fn reset_detail_uses_only_unexpired_available_records() {
        let value = json!({"available_count": 2, "credits": [
            {"status": "available", "expires_at": "2027-01-03T00:00:00Z"},
            {"status": "available", "expires_at": "2027-01-01T00:00:00Z"},
            {"status": "used", "expires_at": null}
        ]});
        let now = date(&json!("2027-01-02T00:00:00Z")).unwrap();
        let result = parse_reset_credits(&value, now, ResetCreditFeed::AccountHistory).unwrap();
        assert_eq!(result.available_count, 1);
        assert_eq!(
            result.next_expires_at_ms,
            date(&json!("2027-01-03T00:00:00Z"))
        );
        assert_eq!(result.server_available_count, Some(2));
        assert_eq!(result.credits.len(), 3);
    }
    #[test]
    fn missing_quota_is_not_zero_usage() {
        assert!(parse_codex(&json!({"rateLimits": {}})).is_err());
        assert!(parse_claude(&json!({})).is_err());
        assert!(parse_grok(
            [grok_record(
                json!({"monthlyLimit":{"val":0},"used":{"val":3}})
            )],
            0
        )
        .is_err());
        assert!(parse_antigravity(&json!({})).is_err());
        assert!(parse_antigravity(&json!({"response":{"groups":[]}})).is_err());
    }

    #[test]
    fn codex_keeps_explicit_windows_and_assigns_unknown_windows_to_the_vacancy() {
        let parse = |primary, secondary| {
            parse_codex(&json!({"rateLimits": {"primary": primary, "secondary": secondary}}))
                .unwrap()
        };
        let primary_weekly = parse(
            json!({"usedPercent": 12, "windowDurationMins": 10080}),
            json!({"usedPercent": 30}),
        );
        assert_eq!(primary_weekly.weekly.unwrap().used_percent, 12.0);
        assert_eq!(primary_weekly.session.unwrap().used_percent, 30.0);
        let secondary_session = parse(
            json!({"usedPercent": 12}),
            json!({"usedPercent": 30, "windowDurationMins": 300}),
        );
        assert_eq!(secondary_session.weekly.unwrap().used_percent, 12.0);
        assert_eq!(secondary_session.session.unwrap().used_percent, 30.0);
        let duplicate = parse(
            json!({"usedPercent": 12, "windowDurationMins": 10080}),
            json!({"usedPercent": 30, "windowDurationMins": 10080}),
        );
        assert_eq!(duplicate.weekly.unwrap().used_percent, 12.0);
        assert!(duplicate.session.is_none());
        assert!(
            serde_json::from_value::<Window>(json!({"usedPercent": 1}))
                .unwrap()
                .usage_known
        );
    }

    fn grok_record(config: Value) -> Value {
        json!({"msg": "billing: fetched credits config", "ctx": {"config": config}})
    }

    #[test]
    fn grok_backfills_usage_only_within_the_latest_billing_cycle() {
        let mut fresh = grok_record(json!({"currentPeriod": {
            "type": "WEEKLY", "end": "2026-12-19T17:00:00Z"
        }}));
        fresh["ts"] = json!("2026-12-12T18:00:00Z");
        let same = grok_record(
            json!({"billingPeriodEnd": "2026-12-19T17:00:00.500Z", "creditUsagePercent": 25}),
        );
        let different = grok_record(
            json!({"billingPeriodEnd": "2026-12-12T17:00:00Z", "creditUsagePercent": 88}),
        );
        let undated = grok_record(json!({"creditUsagePercent": 77}));
        let quota = parse_grok(
            [fresh.clone(), undated, same.clone(), different.clone()],
            87,
        )
        .unwrap();
        let window = quota.weekly.unwrap();
        assert!(window.usage_known);
        assert_eq!(window.used_percent, 25.0);
        assert_eq!(window.window_minutes, Some(10080));
        assert_eq!(
            window.resets_at_ms,
            date(&fresh["ctx"]["config"]["currentPeriod"]["end"])
        );
        assert_eq!(Some(quota.updated_at_ms), date(&fresh["ts"]));

        let quota = parse_grok([fresh, different, same], 87).unwrap();
        assert_eq!(
            serde_json::to_value(quota).unwrap()["weekly"]["usageKnown"],
            false
        );
    }
    #[test]
    fn optional_claude_windows_remain_absent() {
        let quota = parse_claude(&json!({"seven_day":{"utilization": 45}})).unwrap();
        assert!(quota.session.is_none());
        assert_eq!(quota.weekly.unwrap().used_percent, 45.0);
    }
    #[test]
    fn antigravity_parses_most_constrained_group_and_extracts_windows() {
        let value = json!({
            "response": {
                "groups": [
                    {
                        "displayName": "Gemini Models",
                        "buckets": [
                            {
                                "window": "weekly",
                                "remainingFraction": 0.8,
                                "resetTime": "2026-09-13T13:18:59Z"
                            },
                            {
                                "window": "5h",
                                "remainingFraction": 0.95,
                                "resetTime": "2026-09-11T20:43:08Z"
                            }
                        ]
                    },
                    {
                        "displayName": "Claude and GPT models",
                        "buckets": [
                            {
                                "window": "weekly",
                                "remainingFraction": 0.5,
                                "resetTime": "2026-09-18T15:43:08Z"
                            },
                            {
                                "window": "5h",
                                "remainingFraction": 0.7,
                                "resetTime": "2026-09-11T20:43:08Z"
                            }
                        ]
                    }
                ]
            }
        });
        let quota = parse_antigravity(&value).unwrap();
        assert_eq!(quota.weekly.as_ref().unwrap().used_percent, 50.0);
        assert_eq!(quota.weekly.as_ref().unwrap().window_minutes, Some(10080));
        assert!((quota.session.as_ref().unwrap().used_percent - 30.0).abs() < 0.001);
        assert_eq!(quota.session.as_ref().unwrap().window_minutes, Some(300));
    }
    #[test]
    fn extract_csrf_and_port_from_logs() {
        let main_log = "foo\nSpawning: language_server.exe --csrf_token 3c259d60-d82b-4c44-a723-931c481aef50 --app_data_dir\nbar";
        assert_eq!(
            extract_csrf_token(main_log),
            Some("3c259d60-d82b-4c44-a723-931c481aef50".into())
        );

        let server_log = "I0911 23:42:31.653621 1 server.go:607] Language server listening on random port at 52960 for HTTP\n";
        assert_eq!(extract_http_port(server_log), Some(52960));
    }
}

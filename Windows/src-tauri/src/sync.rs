use serde::{Deserialize, Serialize};
use std::{borrow::Borrow, collections::BTreeMap, path::Path};
use tokenbar_helper::{
    ActivityCostSource, ActivitySnapshot, ActivityTotals, DailySummary, StatisticsTimeZone,
};
use zeroize::{Zeroize, Zeroizing};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Remote {
    pub device_id: String,
    pub device_name: String,
    pub snapshot: ActivitySnapshot,
}

#[cfg(windows)]
pub(super) fn crypt(input: &[u8], protect: bool) -> Result<Vec<u8>, String> {
    use windows_sys::Win32::{
        Foundation::LocalFree,
        Security::Cryptography::{
            CryptProtectData, CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
        },
    };
    if input.is_empty() || input.len() > 65 * 1024 * 1024 {
        return Err("同步凭据大小无效。".into());
    }
    let source = CRYPT_INTEGER_BLOB {
        cbData: input.len() as u32,
        pbData: input.as_ptr() as *mut _,
    };
    let mut output = CRYPT_INTEGER_BLOB {
        cbData: 0,
        pbData: std::ptr::null_mut(),
    };
    // DPAPI binds the encrypted token to the current Windows user.
    unsafe {
        let ok = if protect {
            CryptProtectData(
                &source,
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        } else {
            CryptUnprotectData(
                &source,
                std::ptr::null_mut(),
                std::ptr::null(),
                std::ptr::null(),
                std::ptr::null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output,
            )
        };
        if ok == 0 {
            return Err("Windows 无法保护或解密同步凭据。".into());
        }
        let bytes = std::slice::from_raw_parts_mut(output.pbData, output.cbData as usize);
        let copy = bytes.to_vec();
        bytes.zeroize();
        LocalFree(output.pbData.cast());
        Ok(copy)
    }
}
#[cfg(not(windows))]
pub(super) fn crypt(_: &[u8], _: bool) -> Result<Vec<u8>, String> {
    Err("同步凭据存储需要 Windows DPAPI。".into())
}

pub fn save_token(dir: &Path, token: String) -> Result<(), String> {
    let token = Zeroizing::new(token);
    if !(32..=512).contains(&token.len())
        || !token.is_ascii()
        || token.chars().any(char::is_whitespace)
    {
        return Err("同步访问令牌须为 32–512 个不含空白的 ASCII 字符。".into());
    }
    let protected = crypt(token.as_bytes(), true)?;
    let temp = dir.join("sync-token.tmp");
    std::fs::write(&temp, protected).map_err(|_| "无法保存同步凭据。")?;
    std::fs::rename(temp, dir.join("sync-token.protected")).map_err(|_| "无法保存同步凭据。".into())
}
pub fn has_token(dir: &Path) -> bool {
    dir.join("sync-token.protected").is_file()
}

// Choose a device's newest observation before checking the statistics day or time zone.
// Filtering first could silently use a stale observation from before a settings change.
pub fn latest_by_device<T: Borrow<Remote>>(
    rows: impl IntoIterator<Item = T>,
) -> BTreeMap<String, T> {
    let mut latest = BTreeMap::<String, T>::new();
    for row in rows {
        let id = row.borrow().device_id.to_ascii_lowercase();
        if latest.get(&id).is_none_or(|old| {
            row.borrow().snapshot.generated_at_ms > old.borrow().snapshot.generated_at_ms
        }) {
            latest.insert(id, row);
        }
    }
    latest
}

fn latest_day(snapshot: &ActivitySnapshot) -> Option<&str> {
    snapshot.days.iter().map(|day| day.date.as_str()).max()
}

fn displayed_snapshots(dashboard: &crate::Dashboard) -> Option<Vec<&ActivitySnapshot>> {
    let local = dashboard.snapshot.as_deref()?;
    let day = latest_day(local);
    let mut snapshots = vec![local];
    if day.is_some() && dashboard.settings.sync_enabled && dashboard.settings.sync_all_devices {
        snapshots.extend(
            latest_by_device(dashboard.remote_snapshots.iter())
                .into_values()
                .map(|row| &row.snapshot)
                .filter(|snapshot| {
                    snapshot.schema_version > 0
                        && snapshot.timezone == local.timezone
                        && latest_day(snapshot) == day
                }),
        );
    }
    Some(snapshots)
}

fn source_today<'a>(
    snapshot: &'a ActivitySnapshot,
    platform: &str,
) -> Option<(&'a ActivityTotals, &'a [DailySummary])> {
    if !snapshot.sources.is_empty() {
        return snapshot
            .sources
            .iter()
            .find(|source| source.platform == platform)
            .map(|source| (&source.today, source.days.as_slice()));
    }
    let is_non_codex = |name: &str| !name.is_empty() && name != "codex";
    if platform != "codex"
        || snapshot
            .sessions
            .iter()
            .any(|session| is_non_codex(&session.platform))
        || snapshot
            .days
            .iter()
            .flat_map(|day| &day.models)
            .any(|model| is_non_codex(&model.platform))
    {
        return None;
    }
    Some((&snapshot.today, &snapshot.days))
}

fn token_count(totals: &ActivityTotals) -> i64 {
    let t = &totals.tokens;
    [t.input, t.output, t.cache_read, t.cache_write, t.reasoning]
        .into_iter()
        .fold(0_i64, |sum, count| sum.saturating_add(count.max(0)))
}

pub fn displayed_today(dashboard: &crate::Dashboard, platform: &str) -> Option<i64> {
    displayed_snapshots(dashboard)?
        .into_iter()
        .filter_map(|snapshot| source_today(snapshot, platform))
        .map(|(totals, _)| token_count(totals))
        .reduce(i64::saturating_add)
}

pub fn displayed_cost(dashboard: &crate::Dashboard, platform: &str) -> Option<f64> {
    cost_for(
        &displayed_snapshots(dashboard)?,
        platform,
        dashboard.settings.statistics_time_zone,
    )
}

fn cost_for(
    snapshots: &[&ActivitySnapshot],
    platform: &str,
    zone: StatisticsTimeZone,
) -> Option<f64> {
    let local = snapshots.first()?;
    let mut sources = snapshots
        .iter()
        .filter_map(|snapshot| source_today(snapshot, platform))
        .peekable();
    sources.peek()?;
    let (count, cost) = sources
        .clone()
        .fold((0_i64, 0.0_f64), |(count, cost), (totals, _)| {
            let value = totals.cost_usd;
            let priced = if value.is_finite() && value > 0.0 {
                value
            } else {
                0.0
            };
            (
                count.saturating_add(token_count(totals)),
                (cost + priced).min(f64::MAX),
            )
        });
    if cost > 0.0 || count == 0 {
        return Some(cost);
    }
    // The panel only merges dates within the local snapshot and uses the selected source's last day.
    let day = sources
        .flat_map(|(_, days)| days)
        .map(|day| day.date.as_str())
        .filter(|date| snapshots.len() == 1 || local.days.iter().any(|day| day.date == *date))
        .max()
        .and_then(|date| chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").ok())?;
    let known = snapshots
        .iter()
        .flat_map(|snapshot| &snapshot.sessions)
        .filter(|session| session.platform == platform)
        .flat_map(|session| &session.requests)
        .flat_map(|turn| {
            if turn.contributions.is_empty() {
                std::slice::from_ref(turn)
            } else {
                &turn.contributions
            }
        })
        .any(|request| {
            request.cost_source != ActivityCostSource::Unknown
                && zone.date_at_ms(request.ended_at_ms) == Some(day)
        });
    known.then_some(0.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn legacy_snapshot() -> ActivitySnapshot {
        let mut snapshot = tokenbar_helper::build_snapshot(
            vec![],
            chrono::NaiveDate::from_ymd_opt(2026, 9, 5).unwrap(),
            1200,
            "UTC".into(),
            1,
        )
        .unwrap();
        snapshot.sources.clear();
        snapshot
    }

    #[test]
    fn legacy_root_totals_are_codex_only_and_reject_non_codex_evidence() {
        let mut snapshot = legacy_snapshot();
        snapshot.today.tokens.output = 100;
        assert_eq!(
            token_count(source_today(&snapshot, "codex").unwrap().0),
            100
        );
        assert!(source_today(&snapshot, "claude").is_none());
        snapshot.days[0]
            .models
            .push(tokenbar_helper::DailyModelSummary {
                platform: "claude".into(),
                model: "fixture".into(),
                provider: "fixture".into(),
                tokens: Default::default(),
                cost_usd: 0.0,
                request_count: 1,
                session_count: 1,
            });
        assert!(source_today(&snapshot, "codex").is_none());
    }

    #[test]
    fn taskbar_cost_distinguishes_unknown_prices_and_observed_zero_on_the_selected_day() {
        let zone = StatisticsTimeZone::Utc;
        let mut local = legacy_snapshot();
        local.today.tokens.output = 100;
        let mut remote = legacy_snapshot();
        remote.today.tokens.output = 200;
        let ended = chrono::DateTime::parse_from_rfc3339("2026-09-05T16:10:00Z")
            .unwrap()
            .timestamp_millis();
        remote.sessions.push(serde_json::from_value(serde_json::json!({
            "id":"s","platform":"codex","startedAtMs":ended,"endedAtMs":ended,"costUsd":0,
            "tokens":{"input":0,"output":200,"cacheRead":0,"cacheWrite":0,"reasoning":0},"models":[],
            "requests":[{
                "id":"t","platform":"codex","sessionId":"s","physicalSessionId":"s","isSubagent":false,
                "model":"fixture","provider":"fixture","startedAtMs":ended,"endedAtMs":ended,
                "tokens":{"input":0,"output":200,"cacheRead":0,"cacheWrite":0,"reasoning":0},
                "costUsd":0,"costSource":"unknown"
            }]
        })).unwrap());
        assert_eq!(cost_for(&[&local, &remote], "codex", zone), None);
        remote.sessions[0].requests[0].cost_source = ActivityCostSource::ProviderReported;
        assert_eq!(cost_for(&[&local, &remote], "codex", zone), Some(0.0));
        let mut component = remote.sessions[0].requests[0].clone();
        component.cost_source = ActivityCostSource::Unknown;
        remote.sessions[0].requests[0].contributions = vec![component];
        assert_eq!(cost_for(&[&local, &remote], "codex", zone), None);
        remote.sessions[0].requests[0].contributions.clear();
        remote.sessions[0].requests[0].ended_at_ms += 86_400_000;
        assert_eq!(cost_for(&[&local, &remote], "codex", zone), None);
        remote.today.cost_usd = 3.5;
        assert_eq!(cost_for(&[&local, &remote], "codex", zone), Some(3.5));

        let local_zone = StatisticsTimeZone::Local;
        let local_day = local_zone.date_at_ms(ended).unwrap().to_string();
        local.days[0].date = local_day.clone();
        remote.days[0].date = local_day.clone();
        remote.today.cost_usd = 0.0;
        remote.sessions[0].requests[0].ended_at_ms = ended;
        assert_eq!(cost_for(&[&local, &remote], "codex", local_zone), Some(0.0));
        if local_day != "2026-09-05" {
            assert_eq!(cost_for(&[&local, &remote], "codex", zone), None);
        }
    }

    #[test]
    fn device_identity_and_recency_match_the_panel() {
        let make = |id: &str, at: i64| Remote {
            device_id: id.into(),
            device_name: "Device".into(),
            snapshot: tokenbar_helper::build_snapshot(
                vec![],
                chrono::NaiveDate::from_ymd_opt(2026, 12, 13).unwrap(),
                at,
                "UTC".into(),
                7,
            )
            .unwrap(),
        };
        let rows = [
            make("test", 12),
            make("TEST", 15),
            make("Test", 13),
            make("b", 7),
        ];
        let newest = latest_by_device(&rows);
        assert_eq!(newest.len(), 2);
        assert_eq!(newest["test"].snapshot.generated_at_ms, 15);
        assert_eq!(latest_by_device(rows)["test"].snapshot.generated_at_ms, 15);
    }

    #[cfg(windows)]
    #[test]
    fn dpapi_round_trip_and_disk_never_contain_plaintext() {
        let dir = tempfile::tempdir().unwrap();
        let token = "test-only-credential-12345678901234567890";
        save_token(dir.path(), token.into()).unwrap();
        let bytes = std::fs::read(dir.path().join("sync-token.protected")).unwrap();
        assert!(!bytes
            .windows(token.len())
            .any(|window| window == token.as_bytes()));
        assert_eq!(crypt(&bytes, false).unwrap(), token.as_bytes());
    }
    #[test]
    fn invalid_token_is_not_saved() {
        let dir = tempfile::tempdir().unwrap();
        assert!(save_token(dir.path(), "short".into()).is_err());
        assert!(!has_token(dir.path()));
    }
}

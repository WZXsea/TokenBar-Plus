//! Snapshot inputs are shared by the resident reader and the independent history query.
use crate::{
    quota::Quotas,
    settings::{Settings, PLATFORMS},
};
use std::{collections::BTreeMap, path::Path, time::Duration};
use tokenbar_helper::{
    speed::{self, SpeedReport},
    ActivitySnapshot,
};

const ACTIVE_MS: i64 = 60_000;
const IDLE_SECONDS: u64 = 300;

pub fn reports(
    snapshot: &ActivitySnapshot,
    settings: &Settings,
    now: i64,
) -> BTreeMap<String, SpeedReport> {
    PLATFORMS
        .into_iter()
        .filter(|name| settings.shows(name))
        .map(|name| (name.to_owned(), speed::summarize(snapshot, name, now)))
        .collect()
}

pub fn latest_main(reports: &BTreeMap<String, SpeedReport>) -> Option<i64> {
    reports
        .values()
        .filter_map(|value| value.main.latest.as_ref().map(|v| v.ended_at_ms))
        .max()
}

pub fn scan_delay(seconds: u64, last: Option<i64>, now: i64) -> Duration {
    let active = last.is_some_and(|at| (0..ACTIVE_MS).contains(&now.saturating_sub(at)));
    let seconds = seconds.clamp(1, 3600);
    Duration::from_secs(if active {
        seconds
    } else {
        seconds.max(IDLE_SECONDS)
    })
}

// Only weekly windows supplied by a service can anchor the "since reset" totals.
pub fn reset_args(quotas: &Quotas, now: i64) -> Vec<String> {
    let mut args = Vec::new();
    for (platform, flag) in [
        ("codex", "--weekly-reset-ms"),
        ("claude", "--claude-weekly-reset-ms"),
        ("grok", "--grok-weekly-reset-ms"),
        ("antigravity", "--antigravity-weekly-reset-ms"),
    ] {
        let Some(window) = quotas.get(platform).and_then(|q| q.weekly.as_ref()) else {
            continue;
        };
        if window.window_minutes == Some(10_080) {
            if let Some(start) = window
                .resets_at_ms
                .filter(|&end| now < end)
                .and_then(|end| end.checked_sub(604_800_000))
                .filter(|&start| start > 0 && start <= now)
            {
                args.extend([flag.into(), start.to_string()]);
            }
        }
    }
    args
}

pub fn snapshot_args(
    dir: &Path,
    settings: &Settings,
    end_date: Option<&str>,
    resets: Vec<String>,
) -> Vec<String> {
    // Network price refresh runs on its own schedule. All snapshots use the on-disk catalog.
    let mut args = vec![
        "--statistics-timezone".into(),
        settings.statistics_time_zone.as_str().into(),
        "--offline-pricing".into(),
        "--days".into(),
    ];
    if let Some(end) = end_date {
        args.extend(["366".into(), "--end-date".into(), end.into()]);
    } else {
        args.push("30".into());
        args.extend(resets);
        let memory = dir.join("memory-telemetry.sqlite");
        if memory.is_file() {
            args.extend([
                "--memory-database".into(),
                memory.to_string_lossy().into_owned(),
            ]);
        }
    }
    if !settings.custom_pricing.is_empty() {
        args.extend([
            "--custom-pricing-json".into(),
            dir.join("custom-pricing.json")
                .to_string_lossy()
                .into_owned(),
        ]);
    }
    args
}

pub fn ensure_zone(
    snapshot: ActivitySnapshot,
    settings: &Settings,
) -> Result<ActivitySnapshot, String> {
    if snapshot.timezone != settings.statistics_time_zone.snapshot_name() {
        return Err("辅助程序返回的统计时区已变化，请重试。".into());
    }
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::quota::{Quota, Window};

    #[test]
    fn local_scan_has_no_network_dependency_and_history_uses_its_own_end_date() {
        let dir = tempfile::tempdir().unwrap();
        let mut settings = Settings::default();
        let live = snapshot_args(dir.path(), &settings, None, vec![]);
        assert_eq!(
            live,
            [
                "--statistics-timezone",
                "utc",
                "--offline-pricing",
                "--days",
                "30"
            ]
        );
        settings.statistics_time_zone = tokenbar_helper::StatisticsTimeZone::Local;
        let year = snapshot_args(dir.path(), &settings, Some("2026-12-13"), vec![]);
        assert_eq!(
            year,
            [
                "--statistics-timezone",
                "local",
                "--offline-pricing",
                "--days",
                "366",
                "--end-date",
                "2026-12-13"
            ]
        );
        let time = chrono::DateTime::parse_from_rfc3339("2026-12-13T00:10:00+08:00")
            .unwrap()
            .timestamp_millis();
        assert_eq!(
            tokenbar_helper::StatisticsTimeZone::Utc
                .date_at_ms(time)
                .unwrap()
                .to_string(),
            "2026-12-12"
        );
    }

    #[test]
    fn idle_backoff_preserves_slower_preferences_and_ignores_invalid_clocks() {
        assert_eq!(scan_delay(1, Some(1), 60_000).as_secs(), 1);
        assert_eq!(scan_delay(2, Some(1), 60_001).as_secs(), 300);
        assert_eq!(scan_delay(900, None, 0).as_secs(), 900);
        assert_eq!(scan_delay(10, Some(5), 4).as_secs(), 300);
    }

    #[test]
    fn detects_boundary_changes_without_waiting_for_a_new_log_file() {
        let mut quotas = Quotas::new();
        let start = 1_770_000_000_000;
        let window = Window {
            used_percent: 12.0,
            usage_known: true,
            window_minutes: Some(10080),
            resets_at_ms: Some(start + 604_800_000),
        };
        quotas.insert(
            "codex".into(),
            Quota {
                weekly: Some(window),
                ..Default::default()
            },
        );
        assert!(reset_args(&quotas, start - 1).is_empty());
        assert_eq!(
            reset_args(&quotas, start),
            ["--weekly-reset-ms", "1770000000000"]
        );
        assert_eq!(
            reset_args(&quotas, start + 604_800_000 - 1),
            ["--weekly-reset-ms", "1770000000000"]
        );
        assert!(reset_args(&quotas, start + 604_800_000).is_empty());
        assert!(reset_args(&quotas, start + 7 * 86_400_000 + 1).is_empty());
    }
}

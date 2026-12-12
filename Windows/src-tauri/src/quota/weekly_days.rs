use super::Quota;
use serde::{Deserialize, Serialize};
use tokenbar_helper::StatisticsTimeZone;

const WEEK_MINUTES: i64 = 10_080;
const WINDOW_TOLERANCE_MS: u64 = 5 * 60_000;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DaySegment {
    pub date: String,
    pub used_percent: f64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Tracking {
    timezone: String,
    #[serde(default)]
    zone: StatisticsTimeZone,
    window_end_ms: i64,
    last_observation_ms: i64,
    high_water: f64,
    segments: Vec<DaySegment>,
}

pub(super) fn record(
    quota: &mut Quota,
    previous: Option<&Quota>,
    zone: StatisticsTimeZone,
    now_ms: i64,
) {
    let Some(window) = quota.weekly.as_ref() else {
        return;
    };
    let Some(end_ms) = window.resets_at_ms else {
        return;
    };
    let Some(start_ms) = end_ms.checked_sub(WEEK_MINUTES * 60_000) else {
        return;
    };
    let sample_ms = quota.updated_at_ms;
    let used = window.used_percent;
    if !window.usage_known
        || window.window_minutes != Some(WEEK_MINUTES)
        || !(0.0..=100.0).contains(&used)
        || !((start_ms..end_ms).contains(&now_ms) && (start_ms..=now_ms).contains(&sample_ms))
    {
        return;
    }
    let timezone = zone.snapshot_name();
    let Some(mut tracking) = previous
        .and_then(|quota| quota.weekly_day_tracking.clone())
        .filter(|old| {
            old.timezone == timezone
                && old.zone == zone
                && old.window_end_ms.abs_diff(end_ms) <= WINDOW_TOLERANCE_MS
                && (start_ms..end_ms).contains(&old.last_observation_ms)
                && old.last_observation_ms <= now_ms
                && sample_ms < old.window_end_ms
                && (0.0..=100.0).contains(&old.high_water)
        })
    else {
        quota.weekly_day_tracking = Some(Tracking {
            timezone,
            zone,
            window_end_ms: end_ms,
            last_observation_ms: sample_ms,
            high_water: used,
            segments: Vec::new(),
        });
        return;
    };

    if sample_ms < tracking.last_observation_ms {
        quota.weekly_day_tracking = Some(tracking);
        return;
    }
    if sample_ms > tracking.last_observation_ms {
        let increment = used - tracking.high_water;
        if increment > 0.0 {
            tracking.high_water = used;
            // An observation exactly at midnight can close the preceding day. Without it,
            // the change across a date boundary has an unknown allocation between days.
            let day = zone.date_at_ms(tracking.last_observation_ms);
            if let Some(day) = day.filter(|&day| zone.date_at_ms(sample_ms - 1) == Some(day)) {
                let date = day.format("%Y-%m-%d").to_string();
                if let Some(last) = tracking
                    .segments
                    .last_mut()
                    .filter(|last| last.date == date)
                {
                    last.used_percent += increment;
                } else {
                    tracking.segments.push(DaySegment {
                        date,
                        used_percent: increment,
                    });
                }
            }
        }
        tracking.last_observation_ms = sample_ms;
        tracking.window_end_ms = end_ms;
    }

    let factor = if used < tracking.high_water {
        used / tracking.high_water
    } else {
        1.0
    };
    quota.weekly_day_segments = tracking
        .segments
        .iter()
        .filter_map(|segment| {
            let used_percent = segment.used_percent * factor;
            (used_percent.is_finite() && used_percent > 0.0).then(|| DaySegment {
                date: segment.date.clone(),
                used_percent,
            })
        })
        .collect();
    quota.weekly_day_tracking = Some(tracking);
}

pub(super) fn discard_stale(quota: &mut Quota, zone: StatisticsTimeZone, now_ms: i64) {
    if !quota.weekly_day_tracking.as_ref().is_some_and(|tracking| {
        tracking.zone == zone
            && tracking.timezone == zone.snapshot_name()
            && now_ms < tracking.window_end_ms
    }) {
        quota.weekly_day_segments.clear();
        quota.weekly_day_tracking = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::quota::Window;

    fn ms(date: &str) -> i64 {
        chrono::DateTime::parse_from_rfc3339(date)
            .unwrap()
            .timestamp_millis()
    }

    fn sample(
        at: &str,
        end: &str,
        used: f64,
        previous: Option<&Quota>,
        zone: StatisticsTimeZone,
    ) -> Quota {
        let at = ms(at);
        let mut quota = Quota {
            weekly: Some(Window {
                used_percent: used,
                usage_known: true,
                window_minutes: Some(WEEK_MINUTES),
                resets_at_ms: Some(ms(end)),
            }),
            updated_at_ms: at,
            ..Default::default()
        };
        record(&mut quota, previous, zone, at);
        quota
    }

    #[test]
    fn counts_same_day_observations_and_leaves_midnight_gaps_unattributed() {
        let zone = StatisticsTimeZone::Utc;
        let end = "2026-12-17T00:00:00Z";
        let a = sample("2026-12-12T21:30:00Z", end, 10.0, None, zone);
        assert!(a.weekly_day_segments.is_empty());
        let b = sample("2026-12-12T23:30:00Z", end, 15.0, Some(&a), zone);
        let c = sample("2026-12-13T01:30:00Z", end, 22.0, Some(&b), zone);
        assert_eq!(c.weekly_day_segments, b.weekly_day_segments);
        let d = sample("2026-12-13T05:30:00Z", end, 25.0, Some(&c), zone);
        assert_eq!(
            d.weekly_day_segments,
            [
                DaySegment {
                    date: "2026-12-12".into(),
                    used_percent: 5.0
                },
                DaySegment {
                    date: "2026-12-13".into(),
                    used_percent: 3.0
                },
            ]
        );
    }

    #[test]
    fn honors_midnight_boundaries_and_discards_tracking_after_reset_or_zone_change() {
        let zone = StatisticsTimeZone::Utc;
        let end = "2026-12-13T12:00:00Z";
        let a = sample("2026-12-12T23:30:00Z", end, 10.0, None, zone);
        let b = sample("2026-12-13T00:00:00Z", end, 15.0, Some(&a), zone);
        assert_eq!(b.weekly_day_segments[0].date, "2026-12-12");
        let corrected = sample("2026-12-13T00:40:00Z", end, 12.0, Some(&b), zone);
        assert_eq!(corrected.weekly_day_segments[0].used_percent, 4.0);
        let same_high_water = sample("2026-12-13T01:00:00Z", end, 15.0, Some(&corrected), zone);
        assert_eq!(same_high_water.weekly_day_segments, b.weekly_day_segments);
        let new_cycle = sample(
            "2026-12-13T12:30:00Z",
            "2026-12-20T12:00:00Z",
            3.0,
            Some(&b),
            zone,
        );
        assert!(new_cycle.weekly_day_segments.is_empty());
        let mut switched = b;
        discard_stale(
            &mut switched,
            StatisticsTimeZone::Local,
            ms("2026-12-13T03:00:00Z"),
        );
        assert!(switched.weekly_day_segments.is_empty());
    }
}

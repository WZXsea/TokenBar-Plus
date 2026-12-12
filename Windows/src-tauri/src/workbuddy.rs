//! WorkBuddy's authenticated website stays in a dedicated WebView profile.
//! Only the typed display projection is sent to the TokenBar panel.
pub mod portal;
use crate::sync;
use chrono::{FixedOffset, NaiveDateTime, TimeZone};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeMap, fs, path::Path};
use tokenbar_helper::{
    credits::{self, Event, Observation, Request, Sample},
    StatisticsTimeZone,
};
use uuid::Uuid;

const CACHE: &str = "workbuddy.protected";
const MAX_RESPONSE: usize = 4 * 1024 * 1024;

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreditGroup {
    pub name: String,
    pub remaining: f64,
    pub expires_at_ms: Option<i64>,
    pub date_label: Option<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Credits {
    pub remaining: f64,
    pub groups: Vec<CreditGroup>,
    pub sampled_at_ms: i64,
    pub ledger_as_of_ms: Option<i64>,
    pub account_scope: String,
    pub baseline_at_ms: i64,
    pub time_zone: String,
    pub is_current_day: bool,
    pub days: Vec<credits::Day>,
    pub plan_type: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Resource {
    kind: String,
    remaining: f64,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct DisplayGroup {
    name: String,
    date: Option<String>,
    remaining: Option<f64>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Summary {
    remaining: Option<f64>,
    groups: Vec<Resource>,
    displayed_remaining: Option<f64>,
    displayed_groups: Vec<DisplayGroup>,
    plan: Option<String>,
    displayed_plan: Option<String>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Overview {
    summary: Option<Summary>,
    needs_login: bool,
    invalid_response: bool,
}
#[derive(Deserialize)]
struct ChargeRow {
    timestamp: i64,
    charged: f64,
}
#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct LedgerPage {
    covered_from: Option<i64>,
    covered_through: Option<i64>,
    rows: Option<Vec<ChargeRow>>,
    finished: bool,
    opens_details: bool,
    needs_login: bool,
}

impl LedgerPage {
    fn observation(&mut self, scope: Uuid, at: i64) -> Option<Observation> {
        let (from, to) = (self.covered_from?, self.covered_through?.min(at));
        let rows = self.rows.take()?;
        if from > to
            || rows
                .iter()
                .any(|r| !r.charged.is_finite() || r.charged < 0.0)
        {
            return None;
        }
        Some(Observation {
            account_scope: scope.to_string(),
            covered_from_ms: from,
            as_of_ms: to,
            events: rows
                .into_iter()
                .filter(|r| (from..=to).contains(&r.timestamp))
                .map(|r| Event {
                    at_ms: r.timestamp,
                    charged: r.charged,
                })
                .collect(),
        })
    }
}

fn label(value: String) -> Option<String> {
    let value = value.trim();
    (!value.is_empty() && value.chars().count() <= 100 && !value.chars().any(char::is_control))
        .then(|| value.to_string())
}

fn portal_date(value: &str) -> Option<(i64, Option<String>)> {
    let index = value.find(|c: char| c.is_ascii_digit())?;
    let naive =
        NaiveDateTime::parse_from_str(value.get(index..index + 19)?, "%Y/%m/%d %H:%M:%S").ok()?;
    let time = FixedOffset::east_opt(8 * 3600)?
        .from_local_datetime(&naive)
        .single()?;
    let label = [
        ("下次刷新时间", "下次刷新"),
        ("最近到期时间", "最近到期"),
        ("到期时间", "到期"),
    ]
    .into_iter()
    .find_map(|(prefix, text)| value.starts_with(prefix).then(|| text.to_string()));
    Some((time.timestamp_millis(), label))
}

impl Summary {
    fn groups(&self) -> Vec<CreditGroup> {
        let mut values = BTreeMap::<String, f64>::new();
        for item in &self.groups {
            let name = match item.kind.as_str() {
                "plan_base" => "套餐基础积分",
                "plan_bonus" => "套餐赠送积分",
                "model_exclusive" => "模型专属积分",
                "addon" => "购买积分",
                "benefit" => "平台奖励积分",
                other
                    if (1..=40).contains(&other.len())
                        && other.bytes().all(|c| c.is_ascii_lowercase() || c == b'_') =>
                {
                    other
                }
                _ => continue,
            };
            if item.remaining.is_finite() && item.remaining >= 0.0 {
                *values.entry(name.into()).or_default() += item.remaining;
            }
        }
        let mut output = Vec::<CreditGroup>::new();
        for entry in &self.displayed_groups {
            let Some(name) = label(entry.name.clone()) else {
                continue;
            };
            if output.iter().any(|group| group.name == name) {
                continue;
            }
            let Some(remaining) = values
                .remove(&name)
                .or(entry.remaining)
                .filter(|v| v.is_finite() && *v >= 0.0)
            else {
                continue;
            };
            let date = entry.date.as_deref().and_then(portal_date);
            output.push(CreditGroup {
                name,
                remaining,
                expires_at_ms: date.as_ref().map(|v| v.0),
                date_label: date.and_then(|v| v.1),
            });
        }
        output.extend(
            values
                .into_iter()
                .filter(|(_, amount)| amount.is_finite())
                .map(|(name, remaining)| CreditGroup {
                    name,
                    remaining,
                    expires_at_ms: None,
                    date_label: None,
                }),
        );
        output
    }
}

#[derive(Clone, Serialize, Deserialize)]
struct Saved {
    state: credits::State,
    groups: Vec<CreditGroup>,
    plan: Option<String>,
}

impl Saved {
    // Preserve the isolated WebView profile across an offline first launch.
    // A connection without a confirmed sample never produces a numeric balance.
    fn pending(scope: Uuid) -> Self {
        Self {
            state: credits::State {
                account_scope: scope.to_string(),
                reading: None,
                events: Vec::new(),
                intervals: Vec::new(),
            },
            plan: None,
            groups: Vec::new(),
        }
    }

    fn project(
        old: Option<&Self>,
        scope: Uuid,
        zone: StatisticsTimeZone,
        now: i64,
        balance: Option<(Summary, i64)>,
        observation: Option<Observation>,
    ) -> Result<(Self, Credits), &'static str> {
        let key = scope.to_string();
        let previous = old.filter(|last| last.state.account_scope == key);
        let mut groups = previous.map(|v| v.groups.clone()).unwrap_or_default();
        let mut plan = previous.and_then(|v| v.plan.clone());
        let mut sample = None;
        if let Some((info, at)) = balance {
            if previous
                .and_then(|v| v.state.reading.as_ref())
                .is_none_or(|r| r.latest.sampled_at_ms < at)
            {
                let amount = info
                    .remaining
                    .or(info.displayed_remaining)
                    .ok_or("missing balance")?;
                if info.groups.len() > 256 || info.displayed_groups.len() > 128 {
                    return Err("invalid group count");
                }
                sample = Some(Sample {
                    balance: amount,
                    sampled_at_ms: at,
                });
                groups = info.groups();
                plan = info
                    .displayed_plan
                    .and_then(label)
                    .or_else(|| info.plan.and_then(label));
            }
        }
        let result = credits::summarize(Request {
            account_scope: key.clone(),
            statistics_time_zone: zone,
            now_ms: now,
            previous: previous.map(|v| v.state.clone()),
            sample,
            observation,
        })?;
        let reading = result.state.reading.as_ref().ok_or("missing sample")?;
        let display = Credits {
            remaining: reading.latest.balance,
            sampled_at_ms: reading.latest.sampled_at_ms,
            baseline_at_ms: reading.baseline.sampled_at_ms,
            time_zone: zone.snapshot_name(),
            is_current_day: result.is_current_day,
            ledger_as_of_ms: result.state.intervals.last().map(|v| v.end_ms),
            account_scope: key,
            groups: groups.clone(),
            days: result.days,
            plan_type: plan.clone(),
        };
        Ok((
            Self {
                state: result.state,
                groups,
                plan,
            },
            display,
        ))
    }

    fn load(dir: &Path) -> Option<Self> {
        let file = dir.join(CACHE);
        if fs::metadata(&file).ok()?.len() > 16 * 1024 * 1024 {
            return None;
        }
        let bytes = sync::crypt(&fs::read(file).ok()?, false).ok()?;
        serde_json::from_slice(&bytes).ok()
    }

    fn save(&self, dir: &Path) -> Result<(), String> {
        let data = serde_json::to_vec(self).map_err(|_| "积分缓存编码失败。")?;
        let bytes = sync::crypt(&data, true).map_err(|_| "Windows 未能保护本机积分缓存。")?;
        let tmp = dir.join("workbuddy.protected.tmp");
        fs::write(&tmp, bytes)
            .and_then(|_| fs::rename(tmp, dir.join(CACHE)))
            .map_err(|_| "未能保存本机积分缓存。".into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn example(balance: f64) -> Summary {
        serde_json::from_value(json!({
            "remaining":balance,"displayedRemaining":1,"plan":"PRO",
            "groups":[{"kind":"benefit","remaining": 500.5},{"kind":"benefit","remaining":30.75}],
            "displayedGroups":[{"name":"套餐基础积分","remaining":10},
                {"name":"平台奖励积分","remaining":20,"date":"最近到期时间 2026/12/14 00:00:00"}]
        }))
        .unwrap()
    }
    #[test]
    fn preserves_display_order_authoritative_totals_and_shanghai_expiry() {
        let (saved, c) = Saved::project(
            None,
            Uuid::new_v4(),
            StatisticsTimeZone::Utc,
            1_000,
            Some((example(541.25), 998)),
            None,
        )
        .unwrap();
        assert_eq!(c.remaining, 541.25);
        assert_eq!(c.groups[0].name, "套餐基础积分");
        assert_eq!(c.groups[1].remaining, 531.25);
        assert_eq!(c.groups[1].date_label.as_deref(), Some("最近到期"));
        assert_eq!(
            c.groups[1].expires_at_ms,
            Some(
                chrono::DateTime::parse_from_rfc3339("2026-12-13T16:00:00Z")
                    .unwrap()
                    .timestamp_millis()
            )
        );
        assert!(saved.state.intervals.is_empty());
        assert!(c.days.iter().all(|d| d.amount.is_none()));
    }
    #[test]
    fn late_balances_and_another_accounts_pages_do_not_replace_current_results() {
        let scope = Uuid::new_v4();
        let (old, _) = Saved::project(
            None,
            scope,
            StatisticsTimeZone::Utc,
            20,
            Some((example(42.0), 18)),
            None,
        )
        .unwrap();
        let mut ledger: LedgerPage =
            serde_json::from_value(json!({"coveredFrom":0,"coveredThrough":19,
            "rows":[{"timestamp":6,"charged":5.0},{"timestamp":6,"charged":2.5}]}))
            .unwrap();
        let (current, c) = Saved::project(
            Some(&old),
            scope,
            StatisticsTimeZone::Utc,
            20,
            Some((example(33.0), 17)),
            ledger.observation(scope, 18),
        )
        .unwrap();
        assert_eq!(c.remaining, 42.0);
        assert_eq!(c.days[6].amount, Some(7.5));
        let (_, switched) = Saved::project(
            Some(&current),
            Uuid::new_v4(),
            StatisticsTimeZone::Utc,
            21,
            Some((example(5.0), 21)),
            None,
        )
        .unwrap();
        assert_eq!(switched.days[6].amount, None);
        assert_eq!(switched.baseline_at_ms, 21);
        assert!(!serde_json::to_string(&c).unwrap().contains("events"));
    }
}

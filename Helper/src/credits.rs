//! WorkBuddy credit state, independent of quota snapshots and persistence.
//! All timestamps are Unix milliseconds. Amounts follow Swift Double without display rounding.
use crate::StatisticsTimeZone;
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Request {
    pub account_scope: String,
    pub statistics_time_zone: StatisticsTimeZone,
    pub now_ms: i64,
    pub previous: Option<State>,
    pub sample: Option<Sample>,
    pub observation: Option<Observation>,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Sample {
    pub balance: f64,
    pub sampled_at_ms: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Reading {
    pub latest: Sample,
    pub baseline: Sample,
    pub statistics_time_zone: StatisticsTimeZone,
    pub time_zone: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Observation {
    /// Scope captured when the ledger query began.
    pub account_scope: String,
    pub covered_from_ms: i64,
    pub as_of_ms: i64,
    pub events: Vec<Event>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Event {
    pub at_ms: i64,
    pub charged: f64,
}

#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Interval {
    pub start_ms: i64,
    pub end_ms: i64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct State {
    pub account_scope: String,
    pub reading: Option<Reading>,
    /// Sorted, disjoint, inclusive. The last end is the ledger's as-of time.
    pub intervals: Vec<Interval>,
    pub events: Vec<Event>,
}

#[derive(Debug, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum Coverage {
    Complete,
    Partial,
    Unknown,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Day {
    pub date: String,
    pub start_ms: i64,
    pub amount: Option<f64>,
    pub coverage: Coverage,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Summary {
    pub state: State,
    pub is_current_day: bool,
    pub days: Vec<Day>,
}

type Result<T> = std::result::Result<T, &'static str>;
const DAY: i64 = 86_400_000;

fn timestamp(ms: i64) -> Result<()> {
    // Bound calendar arithmetic to civil years 1..=9999.
    if !(-62_135_596_800_000..253_402_300_800_000).contains(&ms) {
        return Err("invalid credit timestamp");
    }
    Ok(())
}

fn validate(ms: i64, amount: f64) -> Result<()> {
    timestamp(ms)?;
    if !amount.is_finite() || amount < 0.0 {
        return Err("invalid credit amount");
    }
    Ok(())
}

fn contains(intervals: &[Interval], at: i64) -> bool {
    let i = intervals.partition_point(|r| r.end_ms < at);
    intervals.get(i).is_some_and(|r| r.start_ms <= at)
}

impl State {
    fn merge(&mut self, observation: Option<Observation>) -> Result<()> {
        let mut end = None;
        for r in &self.intervals {
            timestamp(r.start_ms)?;
            timestamp(r.end_ms)?;
            if r.start_ms > r.end_ms || end.is_some_and(|e| r.start_ms <= e) {
                return Err("invalid credit intervals");
            }
            end = Some(r.end_ms);
        }
        for event in &self.events {
            validate(event.at_ms, event.charged)?;
            if !contains(&self.intervals, event.at_ms) {
                return Err("uncovered credit event");
            }
        }
        if let Some(obs) = observation.filter(|o| o.account_scope == self.account_scope) {
            timestamp(obs.covered_from_ms)?;
            timestamp(obs.as_of_ms)?;
            if obs.covered_from_ms > obs.as_of_ms {
                return Err("invalid credit observation");
            }
            let range = obs.covered_from_ms..=obs.as_of_ms;
            let newer = end.is_none_or(|e| obs.as_of_ms >= e);
            // Replace the entire overlap, including deletions. Equal-time charges are distinct.
            if newer {
                self.events.retain(|e| !range.contains(&e.at_ms));
            }
            for event in obs.events {
                validate(event.at_ms, event.charged)?;
                if range.contains(&event.at_ms) && (newer || !contains(&self.intervals, event.at_ms)) {
                    self.events.push(event);
                }
            }
            self.intervals.push(Interval { start_ms: obs.covered_from_ms, end_ms: obs.as_of_ms });
            self.intervals.sort_by_key(|r| r.start_ms);
        }
        let Some(latest) = self.intervals.iter().map(|r| r.end_ms).max() else { return Ok(()) };
        let floor = latest - 9 * DAY;
        self.events.retain(|e| e.at_ms >= floor);
        self.events.sort_by_key(|e| e.at_ms);
        for mut r in std::mem::take(&mut self.intervals) {
            if r.end_ms < floor { continue; }
            r.start_ms = r.start_ms.max(floor);
            if let Some(last) = self.intervals.last_mut().filter(|p| r.start_ms <= p.end_ms + 1) {
                last.end_ms = last.end_ms.max(r.end_ms);
            } else {
                self.intervals.push(r);
            }
        }
        Ok(())
    }

    fn days(&self, zone: StatisticsTimeZone, now: i64) -> Result<Vec<Day>> {
        let mut days = Vec::with_capacity(7);
        let mut end = now;
        let cutoff = self.intervals.last().map_or(now, |r| now.min(r.end_ms));
        for offset in 0..7 {
            let date = zone.date_at_ms(end).ok_or("invalid statistics date")?;
            let start = zone.day_start_ms(date).ok_or("invalid statistics date")?;
            let through = if offset == 0 { cutoff } else { end };
            let interval = self.intervals.iter().find(|r| r.end_ms >= start && r.start_ms <= through);
            let coverage = match interval {
                None => Coverage::Unknown,
                Some(r) if r.start_ms <= start && r.end_ms >= through => Coverage::Complete,
                Some(_) => Coverage::Partial,
            };
            let amount = interval.map(|_| {
                self.events.iter()
                    .filter(|e| (start..=through).contains(&e.at_ms))
                    .fold(0.0_f64, |total, event| total + event.charged)
            });
            if amount.is_some_and(|v| !v.is_finite()) { return Err("credit total overflow"); }
            days.push(Day { date: date.to_string(), start_ms: start, coverage, amount });
            end = start - 1;
        }
        days.reverse();
        Ok(days)
    }
}

fn zone_name(zone: StatisticsTimeZone) -> String {
    // On Unix chrono honors TZ even when the system's IANA name differs.
    #[cfg(unix)]
    if zone == StatisticsTimeZone::Local {
        if let Ok(name) = std::env::var("TZ") {
            return name;
        }
    }
    zone.snapshot_name()
}

/// Pass the returned state as previous on the next call. Rotate scope on reauthorization.
pub fn summarize(req: Request) -> Result<Summary> {
    timestamp(req.now_ms)?;
    if req.account_scope.trim().is_empty() { return Err("missing credit scope"); }
    let mut state = req.previous.filter(|s| s.account_scope == req.account_scope)
        .unwrap_or(State {
            account_scope: req.account_scope,
            reading: None,
            intervals: vec![],
            events: vec![],
        });
    let zone = req.statistics_time_zone;
    let name = zone_name(zone);
    let matches = |r: &Reading, at| r.statistics_time_zone == zone && r.time_zone == name
        && zone.date_at_ms(r.baseline.sampled_at_ms) == zone.date_at_ms(at);
    if let Some(r) = &state.reading {
        validate(r.latest.sampled_at_ms, r.latest.balance)?;
        validate(r.baseline.sampled_at_ms, r.baseline.balance)?;
        if r.baseline.sampled_at_ms > r.latest.sampled_at_ms { return Err("invalid credit baseline"); }
    }
    if let Some(sample) = req.sample {
        validate(sample.sampled_at_ms, sample.balance)?;
        let old = state.reading.as_ref();
        if old.is_none_or(|r| sample.sampled_at_ms > r.latest.sampled_at_ms) {
            let baseline = old.filter(|r| matches(r, sample.sampled_at_ms))
                .map_or(sample, |r| r.baseline);
            state.reading = Some(Reading {
                latest: sample,
                baseline,
                statistics_time_zone: zone,
                time_zone: name.clone(),
            });
        }
    }
    let is_current_day = state.reading.as_ref()
        .is_some_and(|r| r.latest.sampled_at_ms <= req.now_ms && matches(r, req.now_ms));
    state.merge(req.observation)?;
    let days = state.days(zone, req.now_ms)?;
    Ok(Summary { state, is_current_day, days })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    fn request() -> Request {
        Request {
            account_scope: "A".into(),
            statistics_time_zone: StatisticsTimeZone::Utc,
            now_ms: 100,
            previous: None,
            sample: Some(Sample { balance: 10.25, sampled_at_ms: 10 }),
            observation: None,
        }
    }

    fn ledger(start: i64, end: i64, charges: &[(i64, f64)]) -> Observation {
        Observation {
            account_scope: "A".into(),
            covered_from_ms: start,
            as_of_ms: end,
            events: charges.iter().map(|&(at_ms, charged)| Event { at_ms, charged }).collect(),
        }
    }

    #[test]
    fn shared_swift_sequence() {
        let fixtures: Value = serde_json::from_str(include_str!("../../Tests/ParityFixtures/credits.json")).unwrap();
        let mut previous = None;
        for step in fixtures["steps"].as_array().unwrap() {
            let mut req: Request = serde_json::from_value(step["request"].clone()).unwrap();
            req.previous = previous;
            let result = summarize(req).unwrap();
            let state = &result.state;
            let reading = state.reading.as_ref().unwrap();
            let expected = &step["expected"];
            assert_eq!(result.days.len(), 7);
            let count = expected["days"].as_array().unwrap().len();
            let days: Vec<_> = result.days[7 - count..].iter().map(|d| {
                json!({"date": d.date, "amount": d.amount, "coverage": d.coverage})
            }).collect();
            assert_eq!(json!({
                "balance": reading.latest.balance, "baseline": reading.baseline.balance,
                "isCurrentDay": result.is_current_day, "days": days,
                "intervalCount": state.intervals.len(), "eventCount": state.events.len()
            }), *expected, "{}", step["name"]);
            previous = Some(serde_json::from_slice(&serde_json::to_vec(state).unwrap()).unwrap());
        }
    }

    #[test]
    fn equal_sample_and_zone_change() {
        let mut req = request();
        req.previous = Some(summarize(req.clone()).unwrap().state);
        req.sample.as_mut().unwrap().balance = 1.0;
        req.statistics_time_zone = StatisticsTimeZone::Local;
        let unchanged = summarize(req.clone()).unwrap();
        assert!(!unchanged.is_current_day);
        assert_eq!(unchanged.state.reading.unwrap().latest.balance, 10.25);
        req.sample.as_mut().unwrap().sampled_at_ms += 1;
        let local = summarize(req).unwrap();
        assert!(local.is_current_day);
        assert_eq!(local.state.reading.unwrap().baseline.balance, 1.0);
    }

    #[test]
    fn empty_covered_day_has_positive_zero_but_missing_day_has_no_amount() {
        let mut req = request();
        req.observation = Some(ledger(0, 100, &[]));
        let days = summarize(req).unwrap().days;
        assert_eq!(days[6].coverage, Coverage::Complete);
        assert_eq!(days[6].amount.unwrap().to_bits(), 0.0_f64.to_bits());
        assert_eq!(days[5].amount, None);
    }

    #[test]
    fn late_ledger_fills_only_gaps_and_replay_replaces() {
        let mut req = request();
        req.observation = Some(ledger(51, 100, &[(51, 3.0), (51, 3.0)]));
        req.previous = Some(summarize(req.clone()).unwrap().state);
        req.observation = Some(ledger(0, 49, &[(49, 2.0)]));
        let gap = summarize(req.clone()).unwrap();
        assert_eq!(gap.days[6].coverage, Coverage::Partial);
        assert_eq!(gap.days[6].amount, Some(8.0));
        req.previous = Some(gap.state);
        req.observation = Some(ledger(50, 60, &[(50, 1.0), (51, 9.0)]));
        let filled = summarize(req.clone()).unwrap();
        assert_eq!(filled.days[6].coverage, Coverage::Complete);
        assert_eq!(filled.days[6].amount, Some(9.0));
        req.previous = Some(filled.state);
        req.observation = Some(ledger(51, 100, &[]));
        assert_eq!(summarize(req).unwrap().days[6].amount, Some(3.0));
    }

    #[test]
    fn clips_history_and_excludes_future_charges() {
        let mut req = request();
        req.observation = Some(ledger(-11 * DAY, 101, &[(99, 1.0), (101, 2.0), (-10 * DAY, 5.0)]));
        let summary = summarize(req).unwrap();
        assert_eq!(summary.state.intervals[0].start_ms, 101 - 9 * DAY);
        assert_eq!(summary.state.events.len(), 2);
        assert_eq!(summary.days[6].amount, Some(1.0));
    }

    #[test]
    fn rejects_invalid_input() {
        for bad in [f64::INFINITY, f64::NAN, -0.01] {
            let mut req = request();
            req.sample.as_mut().unwrap().balance = bad;
            assert!(summarize(req).is_err());
            let mut req = request();
            req.observation = Some(ledger(0, 1, &[(0, bad)]));
            assert!(summarize(req).is_err());
        }
        let mut req = request();
        req.observation = Some(ledger(0, 1, &[(0, f64::MAX), (1, f64::MAX)]));
        assert!(summarize(req).is_err());
        let mut req = request();
        req.now_ms = i64::MAX;
        assert!(summarize(req).is_err());
        let mut req = request();
        req.account_scope.clear();
        assert!(summarize(req).is_err());
    }
}

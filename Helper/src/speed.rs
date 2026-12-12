use std::collections::HashSet;

use serde::Serialize;

use crate::{ActivitySnapshot, RequestSummary};

const POINT_LIMIT: usize = 120;

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedReport {
    pub main: SpeedSeries,
    pub subagents: SpeedSeries,
    pub all: SpeedSeries,
    /// Duration-weighted rate for the full statistics day, including all agents.
    pub today_tokens_per_second: Option<f64>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedSeries {
    pub latest: Option<SpeedPoint>,
    /// Duration-weighted rate across the retained points.
    pub average_tokens_per_second: Option<f64>,
    pub points: Vec<SpeedPoint>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeedPoint {
    pub ended_at_ms: i64,
    pub model: String,
    pub tokens_per_second: f64,
    pub is_subagent: bool,
    pub time_to_first_token_ms: Option<i64>,
    /// Recorded output and reasoning tokens combined.
    pub output_tokens: u64,
    /// Measured model time in milliseconds.
    pub duration_ms: i64,
}

struct Observation {
    id: String,
    started_at_ms: i64,
    point: SpeedPoint,
}

pub fn summarize(snapshot: &ActivitySnapshot, platform: &str, now_ms: i64) -> SpeedReport {
    let cutoff = snapshot.generated_at_ms.min(now_ms);
    let mut observations = Vec::new();
    for session in snapshot
        .sessions
        .iter()
        .filter(|session| session.platform == platform)
    {
        for turn in &session.requests {
            if valid_request(turn, platform, cutoff) {
                collect_observations(turn, turn, &session.id, platform, cutoff, &mut observations);
            }
        }
    }
    observations.sort_by(|left, right| {
        right
            .point
            .ended_at_ms
            .cmp(&left.point.ended_at_ms)
            .then_with(|| right.started_at_ms.cmp(&left.started_at_ms))
            .then_with(|| left.id.cmp(&right.id))
            .then_with(|| {
                right
                    .point
                    .tokens_per_second
                    .total_cmp(&left.point.tokens_per_second)
            })
    });

    let today = snapshot
        .sources
        .iter()
        .find(|source| source.platform == platform)
        .map(|source| &source.today)
        .or_else(|| {
            (platform == "codex"
                && snapshot.sources.is_empty()
                && snapshot
                    .sessions
                    .iter()
                    .all(|session| session.platform == platform))
            .then_some(&snapshot.today)
        });

    SpeedReport {
        main: series(
            observations
                .iter()
                .filter(|sample| !sample.point.is_subagent),
        ),
        subagents: series(
            observations
                .iter()
                .filter(|sample| sample.point.is_subagent),
        ),
        all: series(observations.iter()),
        today_tokens_per_second: today
            .and_then(|totals| totals.average_generation_tokens_per_second)
            .filter(|rate| rate.is_finite() && *rate > 0.0),
    }
}

fn valid_request(request: &RequestSummary, platform: &str, cutoff: i64) -> bool {
    request.platform == platform
        && request.started_at_ms >= 0
        && request.ended_at_ms > request.started_at_ms
        && request.ended_at_ms <= cutoff
}

fn collect_observations(
    request: &RequestSummary,
    turn: &RequestSummary,
    session_id: &str,
    platform: &str,
    cutoff: i64,
    observations: &mut Vec<Observation>,
) {
    if !request.contributions.is_empty() {
        for contribution in &request.contributions {
            collect_observations(
                contribution,
                turn,
                session_id,
                platform,
                cutoff,
                observations,
            );
        }
        return;
    }
    if !valid_request(request, platform, cutoff) {
        return;
    }
    let Some(duration_ms) = request.model_duration_ms.filter(|duration| *duration > 0) else {
        return;
    };
    let output_tokens =
        request.tokens.output.max(0) as u64 + request.tokens.reasoning.max(0) as u64;
    if output_tokens == 0 {
        return;
    }

    // Match the native sample identity and its lexical tie order.
    let id = [
        platform,
        session_id,
        &turn.id,
        &request.physical_session_id,
        &request.id,
    ]
    .map(|part| format!("{}:{part}", part.len()))
    .concat();
    let model = request.model.trim();
    observations.push(Observation {
        id,
        started_at_ms: request.started_at_ms,
        point: SpeedPoint {
            ended_at_ms: request.ended_at_ms,
            model: if model.is_empty() {
                "未知模型"
            } else {
                model
            }
            .to_owned(),
            tokens_per_second: output_tokens as f64 * 1_000.0 / duration_ms as f64,
            is_subagent: request.is_subagent,
            time_to_first_token_ms: request
                .time_to_first_token_ms
                .filter(|duration| *duration >= 0),
            output_tokens,
            duration_ms,
        },
    });
}

fn series<'a>(observations: impl Iterator<Item = &'a Observation>) -> SpeedSeries {
    let mut seen = HashSet::new();
    let mut points = observations
        .filter(|sample| seen.insert(sample.id.as_str()))
        .take(POINT_LIMIT)
        .map(|sample| sample.point.clone())
        .collect::<Vec<_>>();
    let latest = points.first().cloned();
    let (tokens, duration_ms) = points.iter().fold((0.0, 0.0), |(tokens, duration), point| {
        (
            tokens + point.output_tokens as f64,
            duration + point.duration_ms as f64,
        )
    });
    points.reverse();
    SpeedSeries {
        latest,
        average_tokens_per_second: (duration_ms > 0.0).then(|| tokens * 1_000.0 / duration_ms),
        points,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::Deserialize;

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Fixture {
        platform: String,
        now_ms: i64,
        snapshot: ActivitySnapshot,
        expected: serde_json::Value,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!("../../Tests/ParityFixtures/speed.json")).unwrap()
    }

    #[test]
    fn matches_native_speed_fixture() {
        let fixture = fixture();
        let report = summarize(&fixture.snapshot, &fixture.platform, fixture.now_ms);
        assert_eq!(serde_json::to_value(report).unwrap(), fixture.expected);
    }

    #[test]
    fn keeps_the_newest_120_points_per_scope_and_weights_the_retained_window() {
        let mut fixture = fixture();
        let session = &mut fixture.snapshot.sessions[0];
        let template = session.requests[1].clone();
        session.requests = (1..=250)
            .rev()
            .map(|index| RequestSummary {
                id: index.to_string(),
                started_at_ms: 0,
                ended_at_ms: index,
                tokens: crate::TokenBreakdown {
                    output: if index <= 10 { index * 3 } else { index },
                    ..Default::default()
                },
                model_duration_ms: Some(index * 10),
                is_subagent: index % 2 == 0,
                ..template.clone()
            })
            .collect();

        let report = summarize(&fixture.snapshot, &fixture.platform, fixture.now_ms);
        assert_eq!(report.main.points.len(), 120);
        assert_eq!(report.subagents.points.len(), 120);
        assert_eq!(report.all.points.len(), 120);
        assert_eq!(report.main.points[0].ended_at_ms, 11);
        assert_eq!(report.subagents.points[0].ended_at_ms, 12);
        assert_eq!(report.all.points[0].ended_at_ms, 131);
        assert_eq!(report.all.latest.as_ref(), report.all.points.last());
        assert_eq!(report.main.average_tokens_per_second, Some(100.0));
        assert_eq!(report.subagents.average_tokens_per_second, Some(100.0));
        assert_eq!(report.all.average_tokens_per_second, Some(100.0));
        assert_eq!(report.today_tokens_per_second, Some(74.0));
    }

    #[test]
    fn clips_future_turns_and_preserves_full_day_rate() {
        let fixture = fixture();
        let report = summarize(&fixture.snapshot, &fixture.platform, 9_999);
        assert_eq!(report.main.latest.unwrap().ended_at_ms, 2_000);
        assert_eq!(report.today_tokens_per_second, Some(74.0));
        assert_eq!(report.subagents.latest, None);
        assert_eq!(report.subagents.average_tokens_per_second, None);
        assert!(report.subagents.points.is_empty());
    }

    #[test]
    fn uses_top_level_today_only_for_legacy_codex_snapshots() {
        let mut fixture = fixture();
        let snapshot = &mut fixture.snapshot;
        snapshot.sources[1]
            .today
            .average_generation_tokens_per_second = Some(f64::INFINITY);
        assert_eq!(
            summarize(snapshot, "codex", fixture.now_ms).today_tokens_per_second,
            None
        );
        snapshot.sources.clear();
        assert_eq!(
            summarize(snapshot, "codex", fixture.now_ms).today_tokens_per_second,
            Some(700.0)
        );
        assert_eq!(
            summarize(snapshot, "claude", fixture.now_ms).today_tokens_per_second,
            None
        );
        snapshot.sessions.push(crate::SessionSummary {
            platform: "claude".to_owned(),
            ..snapshot.sessions[0].clone()
        });
        assert_eq!(
            summarize(snapshot, "codex", fixture.now_ms).today_tokens_per_second,
            None
        );
    }
}

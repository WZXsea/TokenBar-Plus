use crate::Dashboard;
use std::collections::BTreeMap;
use tokenbar_helper::speed::{SpeedPoint, SpeedReport};

const ACTIVE_MS: i64 = 60_000;
const ROTATE_MS: u64 = 3_000;
const TREND_LIMIT: usize = 30;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Metric {
    TodayTokens,
    WeeklyRemaining,
    SessionRemaining,
    Speed,
    TodayCost,
    Credits,
}

impl Metric {
    fn parse(value: &str) -> Option<Self> {
        match value {
            "todayTokens" => Some(Self::TodayTokens),
            "weeklyRemaining" => Some(Self::WeeklyRemaining),
            "sessionRemaining" => Some(Self::SessionRemaining),
            "speed" => Some(Self::Speed),
            "todayCost" => Some(Self::TodayCost),
            "credits" => Some(Self::Credits),
            _ => None,
        }
    }

    fn label(self) -> &'static str {
        match self {
            Self::TodayTokens => "今日",
            Self::WeeklyRemaining => "周剩",
            Self::SessionRemaining => "窗口",
            Self::Speed => "速度",
            Self::TodayCost => "费用",
            Self::Credits => "积分",
        }
    }

    fn for_platform(platform: &str, rows: [Option<Self>; 2]) -> [Option<Self>; 2] {
        if platform == "workbuddy" && rows == [Some(Self::TodayTokens), Some(Self::WeeklyRemaining)]
        {
            [Some(Self::Credits), Some(Self::Speed)]
        } else {
            rows
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
struct Row {
    metric: Metric,
    value: String,
}

#[derive(Clone, Debug, PartialEq)]
struct ModelRate {
    model: String,
    rate: f64,
}

#[derive(Clone, Debug, Default, PartialEq)]
struct Speed {
    latest: Option<ModelRate>,
    models: Vec<ModelRate>,
    trend: Vec<f64>,
}

impl Speed {
    fn new(report: Option<&SpeedReport>, rotate: bool, sparkline: bool) -> Self {
        let Some(report) = report else {
            return Self::default();
        };
        let latest = report
            .main
            .latest
            .as_ref()
            .filter(|point| valid_rate(point));
        let mut models = BTreeMap::new();
        if rotate {
            for point in report
                .main
                .points
                .iter()
                .rev()
                .filter(|point| valid_rate(point))
            {
                models
                    .entry(point.model.as_str())
                    .or_insert(point.tokens_per_second);
            }
        }
        let mut trend = Vec::new();
        if sparkline {
            trend = report
                .main
                .points
                .iter()
                .rev()
                .filter(|point| valid_rate(point))
                .take(TREND_LIMIT)
                .map(|point| point.tokens_per_second)
                .collect();
            let maximum = trend.iter().copied().fold(0.0, f64::max);
            trend.reverse();
            for value in &mut trend {
                *value /= maximum;
            }
        }
        Self {
            latest: latest.map(|point| ModelRate {
                model: point.model.clone(),
                rate: point.tokens_per_second,
            }),
            models: models
                .into_iter()
                .map(|(model, rate)| ModelRate {
                    model: model.into(),
                    rate,
                })
                .collect(),
            trend,
        }
    }
}

fn valid_rate(point: &SpeedPoint) -> bool {
    point.tokens_per_second.is_finite() && point.tokens_per_second > 0.0
}

#[derive(Clone, Debug, PartialEq)]
pub(super) struct Segment {
    pub(super) platform: &'static str,
    title: &'static str,
    rows: Vec<Row>,
    stale: bool,
    speed: Speed,
    latest_main_ended_at_ms: Option<i64>,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct Model {
    pub(super) enabled: bool,
    pub(super) left: bool,
    pub(super) sparkline: bool,
    pub(super) segments: Vec<Segment>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Tone {
    Neutral,
    Active,
    Slow,
}

impl Tone {
    fn speed(active: bool, rate: f64) -> Self {
        if !active {
            Self::Neutral
        } else if rate < 20.0 {
            Self::Slow
        } else {
            Self::Active
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Line {
    pub(crate) text: String,
    pub(crate) compact: String,
    pub(crate) tone: Tone,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Reading {
    pub(crate) lines: Vec<Line>,
    pub(crate) trend: Vec<f64>,
    pub(crate) trend_tone: Tone,
    pub(crate) accessible_name: String,
}

#[derive(Default)]
pub(super) struct Rotation {
    selected: String,
    next_ms: u64,
}

impl Rotation {
    fn sample<'a>(
        &mut self,
        speed: &'a Speed,
        now_ms: u64,
        paused: bool,
        step: i32,
    ) -> Option<&'a ModelRate> {
        if speed.models.len() < 2 {
            self.selected.clear();
            self.next_ms = 0;
            return speed.latest.as_ref();
        }

        let index = speed
            .models
            .iter()
            .position(|rate| rate.model == self.selected);
        let mut index = index.unwrap_or_else(|| {
            self.next_ms = now_ms + ROTATE_MS;
            speed
                .latest
                .as_ref()
                .and_then(|latest| {
                    speed
                        .models
                        .iter()
                        .position(|rate| rate.model == latest.model)
                })
                .unwrap_or_default()
        });
        if step != 0 {
            index = (index as i32 + step).rem_euclid(speed.models.len() as i32) as usize;
            self.next_ms = now_ms + ROTATE_MS;
        } else if paused {
            self.next_ms = now_ms + ROTATE_MS;
        } else if now_ms >= self.next_ms {
            index = (index + 1) % speed.models.len();
            self.next_ms = now_ms + ROTATE_MS;
        }
        let sample = &speed.models[index];
        if self.selected != sample.model {
            self.selected.clone_from(&sample.model);
        }
        Some(sample)
    }
}

impl Model {
    pub(super) fn visible_indices(&self, count: usize, now_ms: i64) -> Vec<usize> {
        let mut indices: Vec<_> = (0..self.segments.len()).collect();
        if count < indices.len() {
            indices.sort_by_key(|&index| {
                let ended = self.segments[index].active_ended_at(now_ms);
                (std::cmp::Reverse(ended), index)
            });
            indices.truncate(count);
            indices.sort_unstable();
        }
        indices
    }
}

impl Segment {
    fn active_ended_at(&self, now_ms: i64) -> Option<i64> {
        self.latest_main_ended_at_ms.filter(|&ended| {
            let age = now_ms.saturating_sub(ended);
            (0..ACTIVE_MS).contains(&age)
        })
    }

    fn active(&self, now_ms: i64) -> bool {
        self.active_ended_at(now_ms).is_some()
    }

    pub(super) fn needs_timer(&self, now_ms: i64, sparkline: bool) -> bool {
        let has_speed = self.rows.iter().any(|row| row.metric == Metric::Speed);
        self.speed.models.len() > 1 || ((has_speed || sparkline) && self.active(now_ms))
    }

    pub(super) fn reading(
        &self,
        rotation: &mut Rotation,
        wall_ms: i64,
        tick_ms: u64,
        paused: bool,
        step: i32,
        chart: bool,
    ) -> Reading {
        let active = self.active(wall_ms);
        let speed = rotation.sample(&self.speed, tick_ms, paused, step);
        let mut accessible_name = self.title.to_owned();
        let lines = self
            .rows
            .iter()
            .enumerate()
            .map(|(index, row)| {
                let (value, model, tone) = if row.metric == Metric::Speed {
                    speed
                        .map(|sample| {
                            (
                                format_rate(sample.rate),
                                Some(sample.model.as_str()),
                                Tone::speed(active, sample.rate),
                            )
                        })
                        .unwrap_or_else(|| ("—".to_owned(), None, Tone::Neutral))
                } else {
                    (row.value.clone(), None, Tone::Neutral)
                };
                accessible_name.push_str(&format!("，{} {value}", row.metric.label()));
                if let Some(model) = model {
                    accessible_name.push_str(&format!("，{model}"));
                }
                let text = if let (0, Some(model)) = (index, model) {
                    format!("{} {value} · {model}", self.title)
                } else if index == 0 {
                    format!("{} {} {}", self.title, row.metric.label(), value)
                } else if let Some(model) = model {
                    format!("{} {} · {model}", row.metric.label(), value)
                } else {
                    format!("{} {}", row.metric.label(), value)
                };
                let compact = if index == 0 {
                    format!("{} {value}", self.title)
                } else {
                    format!("{} {value}", row.metric.label())
                };
                Line {
                    text,
                    compact,
                    tone,
                }
            })
            .collect();
        if self.stale {
            accessible_name.push_str("（上次结果）");
        }
        accessible_name.push_str("；点击展开");
        Reading {
            lines,
            trend: if chart {
                self.speed.trend.clone()
            } else {
                Vec::new()
            },
            trend_tone: self
                .speed
                .latest
                .as_ref()
                .map(|sample| Tone::speed(active, sample.rate))
                .unwrap_or(Tone::Neutral),
            accessible_name,
        }
    }
}

fn format_rate(rate: f64) -> String {
    let value = match rate {
        1_000_000.0.. => format!("{:.1}M", rate / 1_000_000.0),
        1_000.0.. => format!("{:.1}K", rate / 1_000.0),
        100.0.. => format!("{rate:.0}"),
        10.0.. => format!("{rate:.1}"),
        0.01.. => format!("{rate:.2}"),
        _ => "<0.01".into(),
    };
    format!("{value}t/s")
}

pub(super) fn compact(value: i64) -> String {
    match value {
        v if v >= 1_000_000_000 => format!("{:.0}B", v as f64 / 1_000_000_000.0),
        v if v >= 1_000_000 => format!("{:.0}M", v as f64 / 1_000_000.0),
        v if v >= 1_000 => format!("{:.0}K", v as f64 / 1_000.0),
        v => v.max(0).to_string(),
    }
}

fn remaining(window: Option<&crate::quota::Window>) -> Option<String> {
    let window = window.filter(|window| window.usage_known)?;
    let used = window.used_percent;
    used.is_finite()
        .then(|| format!("{:.0}%", (100.0 - used).clamp(0.0, 100.0).round()))
}

pub(super) fn model(dashboard: &Dashboard) -> Model {
    let settings = &dashboard.settings;
    let top = Metric::parse(&settings.taskbar_top);
    let bottom = Metric::parse(&settings.taskbar_bottom);
    let mut model = Model {
        enabled: settings.taskbar_enabled,
        left: settings.taskbar_position == "left",
        sparkline: settings.taskbar_sparkline,
        ..Model::default()
    };
    if !model.enabled || top.is_none() && bottom.is_none() {
        return model;
    }
    for (platform, title) in [
        ("codex", "Codex"),
        ("claude", "Claude"),
        ("grok", "Grok"),
        ("antigravity", "Antigravity"),
        ("zcode", "ZCode"),
        ("workbuddy", "WorkBuddy"),
    ] {
        if !settings.shows(platform)
            || (settings.taskbar_platform != "all" && settings.taskbar_platform != platform)
        {
            continue;
        }
        let quota = dashboard.quotas.get(platform);
        let metrics = Metric::for_platform(platform, [top, bottom]);
        let has_speed = metrics.contains(&Some(Metric::Speed));
        let rows = metrics
            .into_iter()
            .flatten()
            .map(|metric| {
                let value = match metric {
                    Metric::TodayTokens => {
                        crate::sync::displayed_today(dashboard, platform).map(compact)
                    }
                    Metric::WeeklyRemaining => {
                        remaining(quota.and_then(|quota| quota.weekly.as_ref()))
                    }
                    Metric::SessionRemaining => {
                        remaining(quota.and_then(|quota| quota.session.as_ref()))
                    }
                    Metric::TodayCost => crate::sync::displayed_cost(dashboard, platform)
                        .filter(|cost| cost.is_finite() && *cost >= 0.0)
                        .map(|cost| {
                            if cost > 0.0 && cost < 0.01 {
                                "<$0.01".into()
                            } else {
                                format!("${cost:.2}")
                            }
                        }),
                    Metric::Credits => (platform == "workbuddy")
                        .then(|| dashboard.credit_balance())
                        .flatten()
                        .filter(|balance| balance.is_finite() && *balance >= 0.0)
                        .map(|balance| format!("{balance:.2}")),
                    Metric::Speed => None,
                }
                .unwrap_or_else(|| "—".to_owned());
                Row { metric, value }
            })
            .collect();
        let report = dashboard.speeds.get(platform);
        let latest_main_ended_at_ms = report
            .and_then(|report| report.main.latest.as_ref())
            .filter(|point| valid_rate(point))
            .map(|point| point.ended_at_ms);
        let speed = if has_speed || model.sparkline {
            Speed::new(
                report,
                has_speed && settings.taskbar_rotate_models,
                model.sparkline,
            )
        } else {
            Speed::default()
        };
        model.segments.push(Segment {
            platform,
            title,
            rows,
            speed,
            latest_main_ended_at_ms,
            stale: (dashboard.error.is_some() && dashboard.snapshot.is_some())
                || quota.is_some_and(|quota| {
                    quota.error.is_some() && (quota.session.is_some() || quota.weekly.is_some())
                }),
        });
    }
    model
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokenbar_helper::speed::SpeedSeries;

    fn sample(model: &str, rate: f64, ended_at_ms: i64, is_subagent: bool) -> SpeedPoint {
        SpeedPoint {
            model: model.into(),
            ended_at_ms,
            tokens_per_second: rate,
            is_subagent,
            time_to_first_token_ms: None,
            output_tokens: rate as u64,
            duration_ms: 1000,
        }
    }

    fn report() -> SpeedReport {
        let series = |points: Vec<SpeedPoint>| SpeedSeries {
            latest: points.last().cloned(),
            average_tokens_per_second: None,
            points,
        };
        SpeedReport {
            main: series(vec![
                sample("b", 120.0, 1000, false),
                sample("a", 19.9, 2000, false),
            ]),
            subagents: series(vec![sample("child", 700.0, 60_000, true)]),
            all: series(vec![sample("child", 700.0, 60_000, true)]),
            today_tokens_per_second: None,
        }
    }

    fn speed_segment(rotate: bool, sparkline: bool) -> Segment {
        Segment {
            platform: "codex",
            title: "Codex",
            rows: vec![Row {
                metric: Metric::Speed,
                value: "—".into(),
            }],
            stale: false,
            speed: Speed::new(Some(&report()), rotate, sparkline),
            latest_main_ended_at_ms: Some(2000),
        }
    }

    #[test]
    fn active_tones_use_current_main_sample_and_end_sixty_seconds_after_main_work() {
        let segment = speed_segment(true, true);
        let mut rotation = Rotation::default();
        let live = segment.reading(&mut rotation, 61_999, 0, false, 0, true);
        assert_eq!(live.lines[0].tone, Tone::Slow);
        assert_eq!(live.trend_tone, Tone::Slow);
        assert!(live.accessible_name.contains("19.9t/s"));
        assert_eq!(live.trend, [1.0, 19.9 / 120.0]);

        let idle = segment.reading(&mut rotation, 62_000, 1, false, 0, true);
        assert_eq!(idle.lines[0].tone, Tone::Neutral);
        assert_eq!(idle.trend_tone, Tone::Neutral);
        assert!(!idle.accessible_name.contains("child"));
        let future = segment.reading(&mut rotation, 1_999, 2, false, 0, true);
        assert_eq!(future.lines[0].tone, Tone::Neutral);
    }

    #[test]
    fn rotation_ticks_every_three_seconds_pauses_under_pointer_and_wheel_still_steps() {
        let segment = speed_segment(true, true);
        let mut rotation = Rotation::default();
        for (time, paused, step, name, tone) in [
            (0, false, 0, "a", Tone::Slow),
            (2999, false, 0, "a", Tone::Slow),
            (3000, false, 0, "b", Tone::Active),
            (6000, true, 0, "b", Tone::Active),
            (6100, true, 1, "a", Tone::Slow),
            (6200, true, -1, "b", Tone::Active),
            (9_200, false, 0, "a", Tone::Slow),
        ] {
            let view = segment.reading(&mut rotation, 2_000, time, paused, step, true);
            assert!(view.accessible_name.contains(&format!("，{name}")));
            assert_eq!(view.lines[0].tone, tone);
        }
    }

    #[test]
    fn disabled_options_leave_no_rotation_or_sparkline_state() {
        let segment = speed_segment(false, false);
        let mut rotation = Rotation::default();
        let view = segment.reading(&mut rotation, 62_000, 0, false, 1, false);
        assert!(segment.speed.models.is_empty());
        assert!(view.trend.is_empty());
        assert!(!segment.needs_timer(62_000, false));
        assert!(view.accessible_name.contains("19.9t/s"));
    }
    #[test]
    fn a_single_available_column_follows_live_main_activity() {
        let codex = speed_segment(false, false);
        let mut workbuddy = codex.clone();
        workbuddy.latest_main_ended_at_ms = Some(3000);
        let model = Model {
            segments: vec![codex, workbuddy],
            ..Default::default()
        };
        assert_eq!(model.visible_indices(1, 62_500), [1]);
        assert_eq!(model.visible_indices(1, 63_000), [0]);
        assert_eq!(model.visible_indices(1, 1_000), [0]);
        assert_eq!(model.visible_indices(2, 62_500), [0, 1]);
    }

    #[test]
    fn constrained_columns_choose_active_platforms_and_preserve_display_order() {
        let segments = [
            None,
            Some(70_000),
            Some(80_000),
            Some(85_000),
            Some(80_000),
            Some(101_000),
        ]
        .into_iter()
        .map(|ended| Segment {
            latest_main_ended_at_ms: ended,
            ..speed_segment(false, false)
        })
        .collect();
        let model = Model {
            segments,
            ..Default::default()
        };
        assert_eq!(model.visible_indices(2, 100_000), [2, 3]);
        assert_eq!(model.visible_indices(3, 100_000), [2, 3, 4]);
        assert_eq!(model.visible_indices(5, 100_000), [0, 1, 2, 3, 4]);
        assert_eq!(model.visible_indices(6, 100_000), [0, 1, 2, 3, 4, 5]);
        assert_eq!(model.visible_indices(2, 161_000), [0, 1]);
    }

    #[test]
    fn unknown_window_keeps_the_remaining_value_missing() {
        let mut window = crate::quota::Window {
            used_percent: 0.0,
            usage_known: false,
            window_minutes: None,
            resets_at_ms: None,
        };
        assert_eq!(remaining(Some(&window)), None);
        window.usage_known = true;
        assert_eq!(remaining(Some(&window)).as_deref(), Some("100%"));
    }

    #[test]
    fn workbuddy_defaults_to_credits_and_speed_and_keeps_a_custom_row_selection() {
        let defaults = [Some(Metric::TodayTokens), Some(Metric::WeeklyRemaining)];
        assert_eq!(Metric::for_platform("codex", defaults), defaults);
        assert_eq!(
            Metric::for_platform("workbuddy", defaults),
            [Some(Metric::Credits), Some(Metric::Speed)]
        );
        let custom = [None, Some(Metric::TodayCost)];
        assert_eq!(Metric::for_platform("workbuddy", custom), custom);
        assert_eq!(remaining(None), None);
    }
}

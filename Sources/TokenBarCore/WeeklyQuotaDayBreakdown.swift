import Foundation

public struct WeeklyQuotaCalendarDay: Equatable, Identifiable, Sendable {
    public var id: String { self.date }

    public let date: String
    /// Nil when no usage can be assigned to this date with the available samples.
    public let usedPercentagePoints: Double?
    public let isPartial: Bool
}

/// Observed changes in the current quota window, grouped by the day of each sample.
public struct WeeklyQuotaDayBreakdown: Equatable, Sendable {
    /// Positive observed usage in chronological order, including any date before `statisticsDays`.
    public let days: [WeeklyQuotaDailyUsage]
    /// Seven consecutive dates in the configured statistics time zone, ending today.
    public let statisticsDays: [WeeklyQuotaCalendarDay]
    /// The current date in the statistics time zone, formatted as yyyy-MM-dd.
    public let todayDateKey: String
    /// The portion of the provider's current total that could not be assigned to a date.
    public let unattributedUsedPercentagePoints: Double
    public let todayUsedPercentagePoints: Double?
    public let yesterdayUsedPercentagePoints: Double?
    /// Usage from older dates plus usage without a known date.
    public let earlierUsedPercentagePoints: Double
    public let totalUsedPercent: Double
    public let todayIsPartial: Bool
    public let yesterdayIsPartial: Bool
    public let wasAdjustedForQuotaCorrection: Bool

    public init(
        snapshot: QuotaSnapshot?,
        history: WeeklyQuotaUsageHistory?,
        at now: Date = Date(),
        statisticsTimeZone: TokenBarStatisticsTimeZone)
    {
        self.init(
            snapshot: snapshot,
            history: history,
            at: now,
            timeZone: statisticsTimeZone == .utc ? .gmt : .autoupdatingCurrent)
    }

    init(
        snapshot: QuotaSnapshot?,
        history: WeeklyQuotaUsageHistory?,
        at now: Date,
        timeZone: TimeZone)
    {
        let reported = snapshot?.weekly
        let total = reported?.usageKnown == true && reported?.usedPercent.isFinite == true
            ? min(100, max(0, reported?.usedPercent ?? 0)) : 0
        let dateFormat = Date.ISO8601FormatStyle(timeZone: timeZone)
            .year().month().day().dateSeparator(.dash)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let todayKey = dateFormat.format(now)
        let yesterdayKey = dateFormat.format(yesterday)
        let dateKeys = (0 ..< 7).reversed().map { offset in
            dateFormat.format(calendar.date(byAdding: .day, value: -offset, to: today) ?? today)
        }
        self.todayDateKey = todayKey
        self.totalUsedPercent = total

        let duration = Double(reported?.windowMinutes ?? 0) * 60
        let windowEnd = reported?.resetsAt
        let windowStart = windowEnd?.addingTimeInterval(-duration)
        let hasCurrentSample = if let snapshot, let weekly = reported,
                                  let start = windowStart, let end = windowEnd {
            weekly.usageKnown && weekly.usedPercent.isFinite && duration > 0
                && end.timeIntervalSinceReferenceDate.isFinite && now >= start && now < end
                && snapshot.updatedAt >= start && snapshot.updatedAt < end && snapshot.updatedAt <= now
        } else {
            false
        }
        let windowStartKey = hasCurrentSample ? windowStart.map { dateFormat.format($0) } : nil
        let zeroThroughKey = hasCurrentSample && reported?.usedPercent == 0
            ? snapshot.map { dateFormat.format($0.updatedAt) } : nil

        func isKnownZero(_ date: String) -> Bool {
            windowStartKey.map { date < $0 } == true || zeroThroughKey.map { date <= $0 } == true
        }

        guard hasCurrentSample,
              let snapshot,
              let start = windowStart,
              let end = windowEnd,
              let history,
              history.validated() != nil,
              history.matches(windowStart: start, windowEnd: end),
              let baseline = Self.continuousBaseline(
                  history: history, start: start, end: end, through: snapshot.updatedAt)
        else {
            self.days = []
            self.statisticsDays = dateKeys.map { date in
                WeeklyQuotaCalendarDay(date: date, usedPercentagePoints: isKnownZero(date) ? 0 : nil,
                    isPartial: false)
            }
            self.unattributedUsedPercentagePoints = total
            self.todayUsedPercentagePoints = nil
            self.yesterdayUsedPercentagePoints = nil
            self.earlierUsedPercentagePoints = total
            self.todayIsPartial = false
            self.yesterdayIsPartial = false
            self.wasAdjustedForQuotaCorrection = false
            return
        }

        let baselineKey = dateFormat.format(baseline.sampledAt)
        let latestObservation = min(history.lastSampledAt, snapshot.updatedAt)
        let latestKey = dateFormat.format(latestObservation)
        let firstDay = calendar.startOfDay(for: baseline.sampledAt)
        let latestDay = calendar.startOfDay(for: latestObservation)
        let todayKnown = firstDay <= today && latestDay >= today
        let yesterdayKnown = firstDay <= yesterday && latestDay >= yesterday
        let increments = history.increments.filter {
            $0.sampledAt > baseline.sampledAt && $0.sampledAt >= start
                && $0.sampledAt < end && $0.sampledAt <= snapshot.updatedAt
                && $0.sampledAt <= now
        }
        let usageByDate = increments.reduce(into: [String: Double]()) { days, increment in
            days[dateFormat.format(increment.sampledAt), default: 0] += increment.usedPercentagePoints
        }

        // A provider correction may lower the current total below the history high-water mark.
        // Apply the same factor to observed day contributions and leave the remainder unattributed.
        let observedTotal = baseline.usedPercent + increments.reduce(0) { $0 + $1.usedPercentagePoints }
        let factor = observedTotal > total ? total / observedTotal : 1
        var attributed = 0.0
        let days: [WeeklyQuotaDailyUsage] = usageByDate.keys.sorted().compactMap { date in
            let usage = min(max(0, total - attributed), usageByDate[date, default: 0] * factor)
            guard usage > 0 else { return nil }
            attributed += usage
            return WeeklyQuotaDailyUsage(
                date: date, usedPercentagePoints: usage, isPartial: baseline.usedPercent > 0 && date == baselineKey)
        }
        self.days = days
        let observedDays = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
        self.statisticsDays = dateKeys.map { date in
            if let observed = observedDays[date] {
                return WeeklyQuotaCalendarDay(date: date, usedPercentagePoints: observed.usedPercentagePoints,
                    isPartial: observed.isPartial)
            }
            let hasKnownZero = isKnownZero(date) || (baseline.usedPercent == 0 && date <= baselineKey)
            let isPartial = !hasKnownZero && baseline.usedPercent > 0 && date == baselineKey
            let isCovered = baselineKey <= date && date <= latestKey
            let usage: Double? = hasKnownZero || (isCovered && !isPartial) ? 0 : nil
            return WeeklyQuotaCalendarDay(date: date, usedPercentagePoints: usage, isPartial: isPartial)
        }
        self.unattributedUsedPercentagePoints = max(0, total - attributed)
        let todayValue = days.first(where: { $0.date == todayKey })?.usedPercentagePoints ?? 0
        let yesterdayValue = days.first(where: { $0.date == yesterdayKey })?.usedPercentagePoints ?? 0
        self.todayUsedPercentagePoints = todayKnown ? todayValue : nil
        self.yesterdayUsedPercentagePoints = yesterdayKnown ? yesterdayValue : nil
        self.earlierUsedPercentagePoints = max(0, total - todayValue - yesterdayValue)
        self.todayIsPartial = todayKnown && baseline.usedPercent > 0 && baselineKey == todayKey
        self.yesterdayIsPartial = yesterdayKnown && baseline.usedPercent > 0 && baselineKey == yesterdayKey
        self.wasAdjustedForQuotaCorrection = observedTotal > total + 1e-9
    }

    /// Older caches may contain extra baselines caused by small reset-time changes.
    /// Recover only chains whose recorded increments fully explain every later baseline.
    /// A real reset changes the window boundary or breaks this arithmetic continuity.
    private static func continuousBaseline(
        history: WeeklyQuotaUsageHistory, start: Date, end: Date, through sampledAt: Date)
        -> WeeklyQuotaTrackingBaseline?
    {
        let candidates = history.baselines.filter {
            $0.sampledAt >= start && $0.sampledAt < end && $0.sampledAt <= sampledAt
        }
        guard var baseline = candidates.last else {
            // A sole baseline can sit just before a slightly revised window start.
            // Once a baseline exists inside this window, recovery stays strictly inside it.
            return history.baselines.last(where: {
                $0.sampledAt < start && $0.sampledAt >= start.addingTimeInterval(-300)
                    && $0.sampledAt <= sampledAt
            })
        }
        for preceding in candidates.dropLast().reversed() {
            let increment = history.increments.lazy.filter {
                $0.sampledAt > preceding.sampledAt && $0.sampledAt <= baseline.sampledAt
            }.reduce(0) { $0 + $1.usedPercentagePoints }
            guard baseline.usedPercent >= preceding.usedPercent,
                  abs(preceding.usedPercent + increment - baseline.usedPercent) < 1e-7
            else { break }
            baseline = preceding
        }
        return baseline
    }

}

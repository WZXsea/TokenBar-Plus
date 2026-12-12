import Foundation

public struct WorkBuddyCreditEvent: Codable, Equatable, Sendable {
    public let at: Date
    public let charged: Double

    public init(at: Date, charged: Double) {
        self.at = at
        self.charged = charged
    }
}

public struct WorkBuddyDailyCharge: Equatable, Sendable {
    public enum Coverage: Equatable, Sendable {
        case complete
        case partial
        case unknown
    }

    public let date: Date
    public let amount: Double?
    public let coverage: Coverage

    public init(date: Date, amount: Double?, coverage: Coverage? = nil) {
        self.date = date
        self.amount = amount
        self.coverage = coverage ?? (amount == nil ? .unknown : .complete)
    }
}

public struct WorkBuddyCreditLedger: Codable, Equatable, Sendable {
    public let asOf: Date
    public let coveredFrom: Date
    public let events: [WorkBuddyCreditEvent]
    private let coveredIntervals: [DateInterval]?

    /// The official ledger includes all charges from coveredFrom through asOf.
    public init(asOf: Date, coveredFrom: Date, events: [WorkBuddyCreditEvent]) {
        self.init(asOf: asOf, coveredFrom: coveredFrom,
                  events: events.filter { coveredFrom <= $0.at && $0.at <= asOf }, coveredIntervals: nil)
    }

    private init(asOf: Date, coveredFrom: Date, events: [WorkBuddyCreditEvent], coveredIntervals: [DateInterval]?) {
        self.asOf = asOf
        self.coveredFrom = coveredFrom
        self.events = events
        self.coveredIntervals = coveredIntervals
    }

    var intervals: [DateInterval] {
        guard self.coveredFrom <= self.asOf else { return [] }
        return self.coveredIntervals ?? [DateInterval(start: self.coveredFrom, end: self.asOf)]
    }

    /// Today's amount can be complete through the latest ledger observation.
    public func days(endingAt: Date, count: Int, timeZone: TimeZone) -> [WorkBuddyDailyCharge] {
        Self.days(endingAt: endingAt, count: count, timeZone: timeZone, ledger: self)
    }

    static func days(endingAt: Date, count: Int, timeZone: TimeZone, ledger: Self?) -> [WorkBuddyDailyCharge] {
        guard count > 0 else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let intervals = ledger?.intervals ?? []
        let cutoff = min(endingAt, ledger?.asOf ?? endingAt)
        var chargesByDay: [Date: Double] = [:]
        for event in ledger?.events ?? [] where event.at <= cutoff && intervals.contains(where: { $0.contains(event.at) }) {
            let day = calendar.startOfDay(for: event.at)
            let charge = event.charged.isFinite && event.charged >= 0 ? event.charged : .nan
            chargesByDay[day, default: 0] += charge
        }

        var days: [WorkBuddyDailyCharge] = []
        var date = endingAt
        for offset in 0..<count {
            guard let day = calendar.dateInterval(of: .day, for: date) else { break }
            let charge = chargesByDay[day.start, default: 0]
            // The official query's inclusive cutoff for a closed day is the last millisecond before midnight.
            let dayEnd = offset == 0 ? cutoff : Self.offsettingMilliseconds(day.end, by: -1)
            let overlaps = intervals.contains { $0.start <= dayEnd && day.start <= $0.end }
            let coversDay = intervals.contains { $0.start <= day.start && dayEnd <= $0.end }
            let coverage: WorkBuddyDailyCharge.Coverage = overlaps && charge.isFinite
                ? (coversDay ? .complete : .partial) : .unknown
            days.append(WorkBuddyDailyCharge(
                date: day.start, amount: coverage == .unknown ? nil : charge, coverage: coverage))
            date = day.start.addingTimeInterval(-1)
        }
        return days.reversed()
    }

    func merging(with observation: Self) -> Self {
        let latest = observation.asOf >= self.asOf ? observation : self
        let earlier = observation.asOf >= self.asOf ? self : observation
        let latestIntervals = latest.intervals
        let earlierIntervals = earlier.intervals
        // Keep enough history for seven statistics days across time zone and DST changes.
        let retentionStart = latest.asOf.addingTimeInterval(-9 * 24 * 60 * 60)
        var merged: [DateInterval] = []
        for interval in (latestIntervals + earlierIntervals).sorted(by: { $0.start < $1.start })
            where interval.end >= retentionStart
        {
            let start = max(interval.start, retentionStart)
            if let last = merged.last, start <= Self.offsettingMilliseconds(last.end, by: 1) {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, interval.end))
            } else {
                merged.append(DateInterval(start: start, end: interval.end))
            }
        }
        guard let first = merged.first else { return latest }
        let carried = earlier.events.filter { event in
            event.at >= first.start && earlierIntervals.contains(where: { $0.contains(event.at) })
                && !latestIntervals.contains(where: { $0.contains(event.at) })
        }
        let observed = latest.events.filter { event in
            event.at >= first.start && latestIntervals.contains(where: { $0.contains(event.at) })
        }
        return Self(asOf: latest.asOf, coveredFrom: first.start,
                    events: (carried + observed).sorted { $0.at < $1.at }, coveredIntervals: merged.count > 1 ? merged : nil)
    }

    private static func offsettingMilliseconds(_ date: Date, by offset: Double) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970 + offset / 1_000)
    }
}

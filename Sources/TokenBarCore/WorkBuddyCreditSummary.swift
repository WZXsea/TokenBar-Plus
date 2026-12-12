import Foundation

struct WorkBuddyCreditRequest: Codable, Sendable {
    let accountScope: String
    let statisticsTimeZone: TokenBarStatisticsTimeZone
    let nowMs: Int64
    var previous: State?
    let sample: Sample?
    let observation: Observation?

    struct Sample: Codable, Sendable {
        let balance: Double
        let sampledAtMs: Int64

        var sampledAt: Date { WorkBuddyCreditRequest.date(self.sampledAtMs) }

        init(balance: Double, sampledAtMs: Int64) {
            self.balance = balance
            self.sampledAtMs = sampledAtMs
        }

        init?(_ snapshot: QuotaSnapshot) {
            guard let balance = snapshot.accountCredits?.remaining else { return nil }
            self.init(balance: balance, sampledAtMs: WorkBuddyCreditRequest.milliseconds(snapshot.updatedAt))
        }
    }

    struct Reading: Codable, Sendable {
        let latest: Sample
        let baseline: Sample
        let statisticsTimeZone: TokenBarStatisticsTimeZone
        let timeZone: String
    }

    struct Event: Codable, Sendable {
        let atMs: Int64
        let charged: Double

        init(_ event: WorkBuddyCreditEvent) {
            self.atMs = WorkBuddyCreditRequest.milliseconds(event.at)
            self.charged = event.charged
        }

        var event: WorkBuddyCreditEvent {
            WorkBuddyCreditEvent(at: WorkBuddyCreditRequest.date(self.atMs), charged: self.charged)
        }
    }

    struct Interval: Codable, Sendable {
        let startMs: Int64
        let endMs: Int64

        init(_ interval: DateInterval) {
            self.startMs = WorkBuddyCreditRequest.milliseconds(interval.start)
            self.endMs = WorkBuddyCreditRequest.milliseconds(interval.end)
        }
    }

    struct Observation: Codable, Sendable {
        let accountScope: String
        let coveredFromMs: Int64
        let asOfMs: Int64
        let events: [Event]

        init?(_ ledger: WorkBuddyCreditLedger, accountScope: String) {
            let intervals = ledger.intervals
            guard intervals.count == 1, let interval = intervals.first else { return nil }
            self.accountScope = accountScope
            self.coveredFromMs = WorkBuddyCreditRequest.milliseconds(interval.start)
            self.asOfMs = WorkBuddyCreditRequest.milliseconds(interval.end)
            self.events = ledger.events.map(Event.init)
        }

        var ledger: WorkBuddyCreditLedger {
            WorkBuddyCreditLedger(
                asOf: WorkBuddyCreditRequest.date(self.asOfMs),
                coveredFrom: WorkBuddyCreditRequest.date(self.coveredFromMs),
                events: self.events.map(\.event))
        }
    }

    struct State: Codable, Sendable {
        let accountScope: String
        let reading: Reading?
        let intervals: [Interval]
        let events: [Event]

        init(_ snapshot: QuotaSnapshot, accountScope: String) {
            let reading: Reading?
            if let baseline = snapshot.workBuddyCreditBaseline, let latest = Sample(snapshot) {
                reading = Reading(
                    latest: latest,
                    baseline: Sample(balance: baseline.balance, sampledAtMs: WorkBuddyCreditRequest.milliseconds(baseline.sampledAt)),
                    statisticsTimeZone: baseline.statisticsTimeZone,
                    timeZone: WorkBuddyCreditRequest.zoneName(baseline.statisticsTimeZone, baseline.timeZone))
            } else {
                reading = nil
            }
            self.init(accountScope: accountScope, reading: reading, ledger: snapshot.accountCredits?.ledger)
        }

        init(accountScope: String, reading: Reading?, ledger: WorkBuddyCreditLedger?) {
            self.accountScope = accountScope
            self.reading = reading
            let intervals = ledger?.intervals ?? []
            self.intervals = intervals.map(Interval.init)
            self.events = (ledger?.events ?? []).filter { event in
                intervals.contains { $0.contains(event.at) }
            }.map(Event.init)
        }
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    static func milliseconds(_ date: Date) -> Int64 {
        Int64(exactly: (date.timeIntervalSince1970 * 1_000).rounded()) ?? .max
    }

    static func zoneName(_ statisticsTimeZone: TokenBarStatisticsTimeZone, _ timeZone: TimeZone) -> String {
        statisticsTimeZone == .utc ? "UTC" : timeZone.identifier
    }

    static func dayStart(in timeZone: TimeZone, at date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.startOfDay(for: date)
    }
}

struct WorkBuddyCreditSummary: Decodable, Sendable {
    let state: WorkBuddyCreditRequest.State
    let isCurrentDay: Bool
    let days: [Day]

    struct Day: Decodable, Sendable {
        let date: String
        let startMs: Int64
        let amount: Double?
        let coverage: Coverage

        enum Coverage: String, Decodable, Sendable {
            case complete, partial, unknown

            var chargeCoverage: WorkBuddyDailyCharge.Coverage {
                switch self {
                case .complete: .complete
                case .partial: .partial
                case .unknown: .unknown
                }
            }
        }

        var charge: WorkBuddyDailyCharge {
            WorkBuddyDailyCharge(
                date: WorkBuddyCreditRequest.date(self.startMs), amount: self.amount, coverage: self.coverage.chargeCoverage)
        }
    }
}

protocol WorkBuddyCreditSummarizing: Sendable {
    func summarizeWorkBuddyCredits(_ request: WorkBuddyCreditRequest, timeZone: String) async throws -> WorkBuddyCreditSummary
}

struct WorkBuddyCreditProjection: Sendable {
    let scope: UUID
    let statisticsTimeZone: TokenBarStatisticsTimeZone
    let timeZone: TimeZone
    let dayStart: Date
    let snapshotAt: Date
    let sourceLedger: WorkBuddyCreditLedger?
    let reading: WorkBuddyCreditReading
    let days: [WorkBuddyDailyCharge]
    let state: WorkBuddyCreditRequest.State

    @concurrent
    static func load(
        using service: any WorkBuddyCreditSummarizing,
        scope: UUID,
        timeZone: TimeZone,
        statisticsTimeZone: TokenBarStatisticsTimeZone,
        now: Date,
        current: QuotaSnapshot,
        previous: QuotaSnapshot?,
        previousState: WorkBuddyCreditRequest.State?,
        sample: QuotaSnapshot?,
        observation: WorkBuddyCreditLedger?) async throws -> Self?
    {
        guard current.accountCredits?.accountScope == scope else { return nil }
        let accountScope = scope.uuidString
        let prior = previousState.flatMap { $0.accountScope == accountScope ? $0 : nil }
            ?? previous.flatMap { snapshot in
                snapshot.accountCredits?.accountScope == scope
                    ? WorkBuddyCreditRequest.State(snapshot, accountScope: accountScope) : nil
            }
        let wireObservation = observation.flatMap { WorkBuddyCreditRequest.Observation($0, accountScope: accountScope) }
        // The wire observation covers one interval. For a paginated ledger, pass
        // the accepted Swift merge as state, with the prior balance for Rust to advance.
        let requestState = if observation != nil, wireObservation == nil {
            WorkBuddyCreditRequest.State(accountScope: accountScope, reading: prior?.reading, ledger: current.accountCredits?.ledger)
        } else {
            prior
        }
        let request = WorkBuddyCreditRequest(
            accountScope: accountScope,
            statisticsTimeZone: statisticsTimeZone,
            nowMs: WorkBuddyCreditRequest.milliseconds(now),
            previous: requestState,
            sample: sample.flatMap { $0.accountCredits?.accountScope == scope ? WorkBuddyCreditRequest.Sample($0) : nil },
            observation: wireObservation)
        let zoneName = WorkBuddyCreditRequest.zoneName(statisticsTimeZone, timeZone)
        let summary = try await service.summarizeWorkBuddyCredits(request, timeZone: zoneName)
        let dayStart = WorkBuddyCreditRequest.dayStart(in: timeZone, at: now)
        guard summary.state.accountScope == request.accountScope,
              summary.days.count == 7,
              summary.days.last?.startMs == WorkBuddyCreditRequest.milliseconds(dayStart),
              let reading = summary.state.reading,
              reading.latest.sampledAtMs == WorkBuddyCreditRequest.milliseconds(current.updatedAt),
              reading.latest.balance == current.accountCredits?.remaining,
              let baselineZone = TimeZone(identifier: reading.timeZone)
        else { return nil }
        let baselineAt = current.workBuddyCreditBaseline?.sampledAt
        let preciseBaseline = baselineAt.flatMap {
            WorkBuddyCreditRequest.milliseconds($0) == reading.baseline.sampledAtMs ? $0 : nil
        } ?? reading.baseline.sampledAt
        return Self(
            scope: scope, statisticsTimeZone: statisticsTimeZone, timeZone: timeZone, dayStart: dayStart,
            snapshotAt: current.updatedAt, sourceLedger: current.accountCredits?.ledger,
            reading: WorkBuddyCreditReading(
                balance: reading.latest.balance, baseline: reading.baseline.balance,
                baselineAt: preciseBaseline, sampledAt: current.updatedAt,
                isCurrentDay: summary.isCurrentDay, timeZone: baselineZone),
            days: summary.days.map(\.charge), state: summary.state)
    }
}

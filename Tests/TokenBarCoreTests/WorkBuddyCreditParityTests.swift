import Foundation
import Testing
@testable import TokenBarCore

struct WorkBuddyCreditParityTests {
    private static let testsDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let helper = ProcessInfo.processInfo.environment["TOKENBAR_TEST_HELPER"]
        .map { URL(fileURLWithPath: $0) } ?? Self.testsDirectory.deletingLastPathComponent()
        .appendingPathComponent("Helper/target/debug/tokenbar-helper")

    private struct Fixture: Decodable {
        let steps: [Step]

        struct Step: Decodable {
            let name: String
            var request: WorkBuddyCreditRequest
            let expected: Expected
        }
    }

    private struct Expected: Decodable, Equatable {
        let balance: Double
        let baseline: Double
        let isCurrentDay: Bool
        let intervalCount: Int
        let eventCount: Int
        let days: [Day]

        struct Day: Decodable, Equatable {
            let date: String
            let amount: Double?
            let coverage: String

            init(_ day: WorkBuddyCreditSummary.Day) {
                self.date = day.date
                self.amount = day.amount
                self.coverage = day.coverage.rawValue
            }

            init(_ day: WorkBuddyDailyCharge, timeZone: TimeZone) {
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyy-MM-dd"
                formatter.timeZone = timeZone
                self.date = formatter.string(from: day.date)
                self.amount = day.amount
                switch day.coverage {
                case .complete: self.coverage = "complete"
                case .partial: self.coverage = "partial"
                case .unknown: self.coverage = "unknown"
                }
            }
        }
    }

    private func fixture() throws -> Fixture {
        let url = Self.testsDirectory.appendingPathComponent("ParityFixtures/credits.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    @Test("Swift credit pacing and ledger replay each step of the shared fixture")
    func swiftReplay() throws {
        var snapshot: QuotaSnapshot?
        var scope: String?
        let utc = TimeZone(secondsFromGMT: 0)!
        for step in try self.fixture().steps {
            let request = step.request
            if request.accountScope != scope {
                snapshot = nil
                scope = request.accountScope
            }
            let pacing = WorkBuddyCreditPacing(statisticsTimeZone: request.statisticsTimeZone, timeZone: utc)
            if let sample = request.sample {
                var observed = QuotaSnapshot(
                    session: nil, weekly: nil, resetCredits: nil, updatedAt: sample.sampledAt,
                    accountCredits: WorkBuddyAccountCredits(remaining: sample.balance, groups: []))
                observed.accountCredits?.ledger = snapshot?.accountCredits?.ledger
                snapshot = pacing.recording(observed, after: snapshot) ?? snapshot
            }
            if let observation = request.observation, observation.accountScope == scope {
                let ledger = observation.ledger
                let merged = snapshot?.accountCredits?.ledger?.merging(with: ledger) ?? ledger
                snapshot?.accountCredits?.ledger = merged
            }
            let value = try #require(snapshot)
            let now = WorkBuddyCreditRequest.date(request.nowMs)
            let reading = try #require(pacing.reading(for: value, at: now))
            let ledger = value.accountCredits?.ledger
            let days = WorkBuddyCreditLedger.days(endingAt: now, count: 7, timeZone: utc, ledger: ledger)
            #expect(days.count == 7)
            let actual = Expected(
                balance: reading.balance, baseline: reading.baseline, isCurrentDay: reading.isCurrentDay,
                intervalCount: ledger?.intervals.count ?? 0, eventCount: ledger?.events.count ?? 0,
                days: days.suffix(step.expected.days.count).map { .init($0, timeZone: utc) })
            #expect(actual == step.expected, "\(step.name)")
        }
    }

    @Test("The bundled Helper wire contract replays the same fixture over stdin",
          .enabled(if: FileManager.default.isExecutableFile(atPath: Self.helper.path)))
    func helperReplay() async throws {
        let local = ActivityService(helperURL: Self.helper)
        let synchronized = SynchronizedActivityService(local: local, configuration: {
            Issue.record("Credit summary must not access synchronization configuration")
            return nil
        })
        let service = try #require(synchronized.workBuddyCreditSummarizer)
        var previous: WorkBuddyCreditRequest.State?
        for step in try self.fixture().steps {
            var request = step.request
            request.previous = previous
            let summary = try await service.summarizeWorkBuddyCredits(request, timeZone: "UTC")
            let reading = try #require(summary.state.reading)
            #expect(summary.days.count == 7)
            let actual = Expected(
                balance: reading.latest.balance, baseline: reading.baseline.balance, isCurrentDay: summary.isCurrentDay,
                intervalCount: summary.state.intervals.count, eventCount: summary.state.events.count,
                days: summary.days.suffix(step.expected.days.count).map(Expected.Day.init))
            #expect(actual == step.expected, "\(step.name)")
            previous = summary.state
        }
    }

    @Test("A paginated ledger preserves old charges, unknown days, and equal-time precedence through one Helper call",
          .enabled(if: FileManager.default.isExecutableFile(atPath: Self.helper.path)), arguments: [false, true])
    func paginatedLedgerReplay(keepExistingOverlap: Bool) async throws {
        let scope = UUID()
        let utc = TimeZone(secondsFromGMT: 0)!
        let firstDay = WorkBuddyCreditRequest.date(1_735_689_600_000)
        let secondDay = firstDay.addingTimeInterval(86_400)
        let fourthDay = secondDay.addingTimeInterval(172_800)
        let cutoff = fourthDay.addingTimeInterval(3_600)
        func page(from start: Date, until end: Date, charge: Double) -> WorkBuddyCreditLedger {
            WorkBuddyCreditLedger(asOf: end, coveredFrom: start, events: [.init(at: start, charged: charge)])
        }
        let datedHistory = page(from: secondDay, until: secondDay.addingTimeInterval(86_399.999), charge: 3)
        let previousLedger = datedHistory.merging(with: page(from: fourthDay, until: cutoff, charge: 99))
        let paginated = page(from: firstDay, until: firstDay.addingTimeInterval(86_399.999), charge: 1)
            .merging(with: page(from: fourthDay, until: cutoff, charge: 7))
        #expect(paginated.intervals.count == 2)
        let acceptedLedger = keepExistingOverlap ? paginated.merging(with: previousLedger) : previousLedger.merging(with: paginated)

        func snapshot(balance: Double, at date: Date, ledger: WorkBuddyCreditLedger) -> QuotaSnapshot {
            QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: date,
                          accountCredits: WorkBuddyAccountCredits(remaining: balance, groups: [], ledger: ledger, accountScope: scope))
        }
        let pacing = WorkBuddyCreditPacing(statisticsTimeZone: .utc, timeZone: utc)
        let previous = try #require(pacing.recording(
            snapshot(balance: 120, at: cutoff, ledger: previousLedger), after: nil))
        let observed = snapshot(balance: 100, at: cutoff.addingTimeInterval(1), ledger: acceptedLedger)
        let current = try #require(pacing.recording(observed, after: previous))
        let helper = RecordingCreditHelper(executable: Self.helper)
        let projection = try #require(try await WorkBuddyCreditProjection.load(
            using: helper, scope: scope, timeZone: utc, statisticsTimeZone: .utc,
            now: current.updatedAt, current: current, previous: previous, previousState: nil,
            sample: observed, observation: paginated))
        let requests = await helper.requests
        #expect(requests.count == 1)
        #expect(requests.first?.observation == nil)
        #expect(projection.state.intervals.count == 2)
        #expect(projection.reading.baseline == 120)
        #expect(projection.reading.balance == 100)
        #expect(projection.days.suffix(4).map(\.amount) == [1, 3, nil, keepExistingOverlap ? 99 : 7])
        #expect(projection.days.suffix(4).map(\.coverage) == [.complete, .complete, .unknown, .complete])
    }

    @Test("Process stdin concurrently drains output and times out a non-reading child")
    func boundedProcessInput() async throws {
        let input = Data(repeating: 0x41, count: 256 * 1_024)
        let result = try await ProcessRunner.run(
            executableURL: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: [:], timeout: 3,
            maximumOutputBytes: input.count, standardInput: input)
        #expect(result.stdout == input)
        await #expect(throws: ProcessRunnerError.self) {
            try await ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["2"], environment: [:], timeout: 0.05,
                standardInput: input)
        }
    }

    @MainActor
    @Test("Dashboard uses background credit output, discards late responses, and retains its Swift fallback")
    func dashboardProjection() async throws {
        let firstScope = UUID()
        let secondScope = UUID()
        let now = WorkBuddyCreditRequest.date(1_735_776_005_000)
        let first = Self.snapshot(scope: firstScope, balance: 120, charged: 1, at: now.addingTimeInterval(-2))
        let second = Self.snapshot(scope: secondScope, balance: 80, charged: 2, at: now.addingTimeInterval(-1))
        let provider = CreditProjectionQuota(snapshot: first)
        let helper = CreditProjectionProbe()
        let synchronized = SynchronizedActivityService(local: helper, configuration: {
            Issue.record("The desktop credit refresh must use the local helper")
            return nil
        })
        let model = DashboardModel(
            quotaService: provider, activityService: synchronized, cache: nil,
            quotaRefreshInterval: .seconds(300), activityRefreshInterval: .seconds(300),
            statisticsTimeZone: .utc, sleep: { try await Task.sleep(for: $0) }, now: { now })
        defer { model.stop() }

        await model.refreshQuota(for: .workbuddy)
        try await self.wait { await helper.requests.count == 1 }
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 1)
        await model.clearQuota(for: .workbuddy)
        await provider.setSnapshot(second)
        await model.refreshQuota(for: .workbuddy)
        try await self.wait { await helper.requests.count == 2 }
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 2)

        await helper.respond(to: secondScope, amount: 7.25)
        try await self.wait { model.workBuddyDailyCharges(count: 1).first?.amount == 7.25 }
        await helper.respond(to: firstScope, amount: 42)
        try await self.wait { await helper.completed == 2 }
        #expect(model.workBuddyCreditReading()?.balance == 80)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 7.25)
        #expect(model.workBuddyDailyCharges(count: 7).last?.amount == 7.25)
        #expect(await helper.requests.map(\.accountScope) == [firstScope.uuidString, secondScope.uuidString])

        await provider.setSnapshot(Self.snapshot(scope: secondScope, balance: 79, charged: 3, at: now))
        await model.refreshQuota(for: .workbuddy)
        try await self.wait { await helper.requests.count == 3 }
        await helper.respond(to: secondScope, amount: nil)
        try await self.wait { await helper.completed == 3 }
        #expect(model.workBuddyCreditReading()?.balance == 79)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 3)
    }

    @MainActor
    private func wait(for ready: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Credit summary task did not reach the expected state")
        throw CancellationError()
    }

    private static func snapshot(scope: UUID, balance: Double, charged: Double, at: Date) -> QuotaSnapshot {
        let day = WorkBuddyCreditRequest.dayStart(in: TimeZone(secondsFromGMT: 0)!, at: at)
        let ledger = WorkBuddyCreditLedger(asOf: at, coveredFrom: day, events: [WorkBuddyCreditEvent(at: at, charged: charged)])
        return QuotaSnapshot(
            session: nil, weekly: nil, resetCredits: nil, updatedAt: at,
            accountCredits: WorkBuddyAccountCredits(remaining: balance, groups: [], ledger: ledger, accountScope: scope))
    }
}

private actor RecordingCreditHelper: WorkBuddyCreditSummarizing {
    let local: ActivityService
    private(set) var requests: [WorkBuddyCreditRequest] = []

    init(executable: URL) { self.local = ActivityService(helperURL: executable) }

    func summarizeWorkBuddyCredits(_ request: WorkBuddyCreditRequest, timeZone: String) async throws -> WorkBuddyCreditSummary {
        self.requests.append(request)
        return try await self.local.summarizeWorkBuddyCredits(request, timeZone: timeZone)
    }
}

private actor CreditProjectionQuota: QuotaProviding {
    let platform = TokenPlatform.workbuddy
    private var snapshot: QuotaSnapshot

    init(snapshot: QuotaSnapshot) { self.snapshot = snapshot }
    func setSnapshot(_ snapshot: QuotaSnapshot) { self.snapshot = snapshot }
    func fetchQuota() async throws -> QuotaSnapshot { self.snapshot }
}

private actor CreditProjectionProbe: ActivityProviding, WorkBuddyCreditSummarizing {
    private(set) var requests: [WorkBuddyCreditRequest] = []
    private(set) var completed = 0
    private var responses: [String: CheckedContinuation<Double?, Never>] = [:]

    func fetchActivity(sinceWeeklyResetAt: Date?, statisticsTimeZone: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot {
        TestFixtures.activity()
    }

    func respond(to scope: UUID, amount: Double?) {
        self.responses.removeValue(forKey: scope.uuidString)?.resume(returning: amount)
    }

    func summarizeWorkBuddyCredits(_ request: WorkBuddyCreditRequest, timeZone: String) async throws -> WorkBuddyCreditSummary {
        let sample = try #require(request.sample)
        self.requests.append(request)
        let amount = await withCheckedContinuation { continuation in
            self.responses[request.accountScope] = continuation
        }
        self.completed += 1
        guard let amount else { throw ActivityServiceError.emptyOutput }
        let utc = TimeZone(secondsFromGMT: 0)!
        var snapshot = QuotaSnapshot(
            session: nil, weekly: nil, resetCredits: nil, updatedAt: sample.sampledAt,
            accountCredits: WorkBuddyAccountCredits(remaining: sample.balance, groups: []))
        snapshot.workBuddyCreditBaseline = WorkBuddyCreditBaseline(
            balance: sample.balance, sampledAt: sample.sampledAt, statisticsTimeZone: .utc, timeZone: utc)
        let day = WorkBuddyCreditRequest.dayStart(in: utc, at: WorkBuddyCreditRequest.date(request.nowMs))
        let startMs = WorkBuddyCreditRequest.milliseconds(day)
        var days: [WorkBuddyCreditSummary.Day] = []
        for offset in (0..<7).reversed() {
            let instant = startMs - Int64(offset) * 86_400_000
            let isToday = offset == 0
            days.append(WorkBuddyCreditSummary.Day(
                date: "", startMs: instant, amount: isToday ? amount : nil,
                coverage: isToday ? .complete : .unknown))
        }
        let state = WorkBuddyCreditRequest.State(snapshot, accountScope: request.accountScope)
        return WorkBuddyCreditSummary(state: state, isCurrentDay: true, days: days)
    }
}

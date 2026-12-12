import Foundation
import Testing
@testable import TokenBarCore

@Suite("WorkBuddy official credit ledger")
struct WorkBuddyCreditLedgerTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!
    private let accountScope = UUID()

    @Test("Distinguishes partially covered days, empty days and observed charges")
    func checksCoverage() {
        let ledger = WorkBuddyCreditLedger(
            asOf: self.date("2026-12-11T16:00:00Z"), coveredFrom: self.date("2026-12-08T12:00:00Z"),
            events: [
                self.event("2026-12-08T18:00:00Z", 1), self.event("2026-12-09T00:00:00Z", 3.125),
                self.event("2026-12-09T23:59:59Z", 2), self.event("2026-12-11T00:00:00Z", 4),
                self.event("2026-12-11T16:00:00Z", 4), self.event("2026-12-11T16:00:01Z", 9),
            ])

        let days = ledger.days(endingAt: self.date("2026-12-11T17:00:00Z"), count: 4, timeZone: self.utc)
        #expect(days.map(\.date) == [
            self.date("2026-12-08T00:00:00Z"), self.date("2026-12-09T00:00:00Z"),
            self.date("2026-12-10T00:00:00Z"), self.date("2026-12-11T00:00:00Z"),
        ])
        #expect(days.map(\.coverage) == [.partial, .complete, .complete, .complete])
        #expect(days.map(\.amount) == [1, 5.125, 0, 8])

        let beforeLatestCharge = self.date("2026-12-11T15:00:00Z")
        #expect(ledger.days(endingAt: beforeLatestCharge, count: 1, timeZone: self.utc).first?.amount == 4)
        #expect(ledger.days(endingAt: beforeLatestCharge, count: 0, timeZone: self.utc).isEmpty)
    }

    @Test("Old observations stop covering the most recent days after midnight")
    func handlesStaleObservations() {
        let ledger = WorkBuddyCreditLedger(
            asOf: self.date("2026-12-10T23:59:59Z"), coveredFrom: self.date("2026-12-09T00:00:00Z"),
            events: [self.event("2026-12-10T15:00:00Z", 3)])

        let days = ledger.days(endingAt: self.date("2026-12-11T00:00:00Z"), count: 3, timeZone: self.utc)

        #expect(days.map(\.coverage) == [.complete, .partial, .unknown])
        #expect(days.map(\.amount) == [0, 3, nil])
    }

    @Test("An official millisecond cutoff covers the closed day and assigns midnight to the next day")
    func closesDaysAtTheOfficialCutoff() {
        let midnight = self.date("2026-12-11T00:00:00Z")
        let lastMillisecond = Date(timeIntervalSince1970: midnight.timeIntervalSince1970 - 0.001)
        let previous = WorkBuddyCreditLedger(
            asOf: lastMillisecond, coveredFrom: self.date("2026-12-10T00:00:00Z"),
            events: [WorkBuddyCreditEvent(at: lastMillisecond, charged: 3)])
        let daysAtMidnight = previous.days(endingAt: midnight, count: 2, timeZone: self.utc)
        #expect(daysAtMidnight.map(\.coverage) == [.complete, .unknown])
        #expect(daysAtMidnight.map(\.amount) == [3, nil])

        let observedAt = self.date("2026-12-11T02:00:00Z")
        let today = WorkBuddyCreditLedger(
            asOf: observedAt, coveredFrom: midnight, events: [WorkBuddyCreditEvent(at: midnight, charged: 5)])
        let sampledDays = previous.merging(with: today).days(
            endingAt: self.date("2026-12-11T03:00:00Z"), count: 2, timeZone: self.utc)
        #expect(sampledDays.map(\.coverage) == [.complete, .complete])
        #expect(sampledDays.map(\.amount) == [3, 5])
    }

    @Test("Regroups charges and checks coverage by the selected timezone")
    func regroupsByTimeZone() {
        let asOf = self.date("2026-12-10T17:00:00Z")
        let ledger = WorkBuddyCreditLedger(
            asOf: asOf, coveredFrom: self.date("2026-12-09T16:30:00Z"),
            events: [self.event("2026-12-10T15:59:59Z", 8), self.event("2026-12-10T16:00:00Z", 5)])

        let shanghaiDays = ledger.days(endingAt: asOf, count: 2, timeZone: self.shanghai)
        let utcDays = ledger.days(endingAt: asOf, count: 2, timeZone: self.utc)

        #expect(shanghaiDays.map(\.date) == [self.date("2026-12-09T16:00:00Z"), self.date("2026-12-10T16:00:00Z")])
        #expect(shanghaiDays.map(\.coverage) == [.partial, .complete])
        #expect(utcDays.map(\.coverage) == [.partial, .complete])
        #expect(shanghaiDays.map(\.amount) == [8, 5])
        #expect(utcDays.map(\.amount) == [0, 13])
    }

    @Test("Retains the older covered prefix and leaves a disjoint period unverified")
    func mergesOverlappingAndDisjointCoverage() throws {
        let older = WorkBuddyCreditLedger(
            asOf: self.date("2026-12-11T13:00:00Z"), coveredFrom: self.date("2026-12-09T00:00:00Z"),
            events: [self.event("2026-12-09T10:00:00Z", 1), self.event("2026-12-11T12:00:00Z", 5)])
        let newer = WorkBuddyCreditLedger(
            asOf: self.date("2026-12-11T16:00:00Z"), coveredFrom: self.date("2026-12-11T12:00:00Z"),
            events: [self.event("2026-12-11T12:00:00Z", 6), self.event("2026-12-11T15:00:00Z", 3)])
        let merged = older.merging(with: newer).days(endingAt: newer.asOf, count: 3, timeZone: self.utc)
        #expect(merged.map(\.coverage) == [.complete, .complete, .complete])
        #expect(merged.map(\.amount) == [1, 0, 9])

        let disjoint = WorkBuddyCreditLedger(
            asOf: self.date("2026-12-13T16:00:00Z"), coveredFrom: self.date("2026-12-13T00:00:00Z"), events: [])
        let encoded = try JSONEncoder().encode(older.merging(with: disjoint))
        let restored = try JSONDecoder().decode(WorkBuddyCreditLedger.self, from: encoded)
        let days = restored.days(endingAt: disjoint.asOf, count: 5, timeZone: self.utc)
        #expect(days.map(\.coverage) == [.complete, .complete, .partial, .unknown, .complete])
        #expect(days.map(\.amount) == [1, 0, 5, nil, 0])
    }

    @Test("Counts both repeated hours in an autumn daylight saving transition")
    func countsRepeatedHour() {
        let asOf = self.date("2026-11-02T05:00:00Z")
        let ledger = WorkBuddyCreditLedger(
            asOf: asOf, coveredFrom: self.date("2026-11-01T04:00:00Z"),
            events: [
                self.event("2026-11-01T05:30:00Z", 2), self.event("2026-11-01T06:30:00Z", 3),
                self.event("2026-11-02T04:59:59Z", 4), self.event("2026-11-02T05:00:00Z", 8),
            ])

        let days = ledger.days(endingAt: asOf, count: 2, timeZone: TimeZone(identifier: "America/New_York")!)

        #expect(days.map(\.date) == [self.date("2026-11-01T04:00:00Z"), asOf])
        #expect(days.map(\.amount) == [9, 8])
    }

    @Test("Decodes a quota cache that predates the ledger")
    func decodesLegacyCache() throws {
        let snapshot = try JSONDecoder().decode(
            QuotaSnapshot.self, from: Data(#"{"updatedAt":12,"accountCredits":{"remaining":20,"groups":[]}}"#.utf8))

        #expect(snapshot.accountCredits?.remaining == 20)
        #expect(snapshot.accountCredits?.ledger == nil)
    }

    @MainActor
    @Test("Persists the last complete ledger and replaces it on a successful later query")
    func persistsAndReplacesLedger() async throws {
        let firstAt = self.date("2026-12-11T16:00:00Z")
        let secondAt = self.date("2026-12-11T17:00:00Z")
        let thirdAt = self.date("2026-12-11T18:00:00Z")
        let start = self.date("2026-12-11T00:00:00Z")
        let event = self.event("2026-12-11T15:00:00Z", 5)
        let first = WorkBuddyCreditLedger(asOf: firstAt, coveredFrom: start, events: [event])
        let third = WorkBuddyCreditLedger(
            asOf: thirdAt, coveredFrom: start, events: [event, self.event("2026-12-11T17:30:00Z", 2)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = QuotaSnapshotCache(fileURL: directory.appendingPathComponent("quota.json"))
        let provider = LedgerTestProvider(snapshot: self.snapshot(90, at: firstAt), ledger: .success(first))
        let model = self.model(provider: provider, cache: cache, now: thirdAt)

        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 5)

        await provider.setNext(self.snapshot(85, at: secondAt), ledger: .failure(.requestUnavailable))
        await model.refreshQuota(for: .workbuddy)
        let stored = try await cache.loadQuotas()[.workbuddy]
        #expect(stored?.accountCredits?.remaining == 85)
        #expect(stored?.accountCredits?.ledger == first)
        #expect(model.quotaState(for: .workbuddy).errorMessage == nil)

        await provider.setNext(self.snapshot(83, at: thirdAt), ledger: .success(third))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 7)
        #expect(try await cache.loadQuotas()[.workbuddy]?.accountCredits?.ledger == third)
    }

    @MainActor
    @Test("Shows the balance while the ledger loads and discards the previous account's late result")
    func accountChangeInvalidatesInFlightLedger() async throws {
        let observedAt = self.date("2026-12-11T16:00:00Z")
        let first = WorkBuddyCreditLedger(
            asOf: observedAt, coveredFrom: self.date("2026-12-11T00:00:00Z"),
            events: [self.event("2026-12-11T15:00:00Z", 5)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = QuotaSnapshotCache(fileURL: directory.appendingPathComponent("quota.json"))
        let provider = LedgerTestProvider(
            snapshot: self.snapshot(90, at: observedAt), ledger: .success(first), pauseFirstLedger: true)
        let model = self.model(provider: provider, cache: cache, now: observedAt)
        let pending = Task { await model.refreshQuota(for: .workbuddy) }
        await provider.waitForFirstLedger()
        #expect(model.quotaState(for: .workbuddy).value?.accountCredits?.remaining == 90)
        #expect(model.workBuddyDailyCharges(count: 1).first?.coverage == .unknown)

        await model.clearQuota(for: .workbuddy)
        await provider.setNext(self.snapshot(10, at: observedAt), ledger: .failure(.requestUnavailable))
        await model.refreshQuota(for: .workbuddy)
        await provider.resumeFirstLedger()
        await pending.value

        #expect(model.quotaState(for: .workbuddy).value?.accountCredits?.remaining == 10)
        #expect(model.workBuddyDailyCharges(count: 1).first?.coverage == .unknown)
        #expect(try await cache.loadQuotas()[.workbuddy]?.accountCredits?.ledger == nil)
    }

    @MainActor
    @Test("A late ledger can complete a newer balance refresh in the same authorization scope",
          arguments: [false, true])
    func handlesLateLedgerFromTheSameAccount(firstRequestReportsExpiry: Bool) async throws {
        let firstAt = self.date("2026-12-11T16:00:00Z")
        let secondAt = self.date("2026-12-11T17:00:00Z")
        let ledger = WorkBuddyCreditLedger(
            asOf: firstAt, coveredFrom: self.date("2026-12-11T00:00:00Z"),
            events: [self.event("2026-12-11T15:00:00Z", 5)])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = QuotaSnapshotCache(fileURL: directory.appendingPathComponent("quota.json"))
        let provider = LedgerTestProvider(
            snapshot: self.snapshot(90, at: firstAt),
            ledger: firstRequestReportsExpiry ? .failure(.authorizationRequired) : .success(ledger), pauseFirstLedger: true)
        let model = self.model(provider: provider, cache: cache, now: secondAt)
        let firstRefresh = Task { await model.refreshQuota(for: .workbuddy) }
        await provider.waitForFirstLedger()

        await provider.setNext(self.snapshot(85, at: secondAt), ledger: .failure(.requestUnavailable))
        await model.refreshQuota(for: .workbuddy)
        await provider.resumeFirstLedger()
        await firstRefresh.value

        #expect(model.quotaState(for: .workbuddy).value?.accountCredits?.remaining == 85)
        #expect(model.quotaState(for: .workbuddy).errorMessage == nil)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == (firstRequestReportsExpiry ? nil : 5))
        #expect(try await cache.loadQuotas()[.workbuddy]?.accountCredits?.ledger == (firstRequestReportsExpiry ? nil : ledger))
    }

    @MainActor
    @Test("Drops old-account credits on an observed scope change even if the new ledger fails")
    func newAccountStartsWithoutOldLedger() async throws {
        let observedAt = self.date("2026-12-11T16:00:00Z")
        let ledger = WorkBuddyCreditLedger(
            asOf: observedAt, coveredFrom: self.date("2026-12-11T00:00:00Z"),
            events: [self.event("2026-12-11T15:00:00Z", 5)])
        let modelProvider = LedgerTestProvider(snapshot: self.snapshot(90, at: observedAt), ledger: .success(ledger))
        let model = self.model(provider: modelProvider, cache: nil, now: observedAt)
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyDailyCharges(count: 1).first?.amount == 5)

        let other = WorkBuddyAccountCredits(remaining: 20, groups: [], accountScope: UUID())
        await modelProvider.setNext(
            QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: observedAt, accountCredits: other),
            ledger: .failure(.requestUnavailable))
        await model.refreshQuota(for: .workbuddy)

        #expect(model.workBuddyCreditReading()?.baseline == 20)
        #expect(model.workBuddyDailyCharges(count: 7).map(\.coverage) == Array(repeating: .unknown, count: 7))
    }

    @MainActor
    @Test("Removes cached credits when the ledger query detects an expired session")
    func ledgerAuthorizationFailureDiscardsAccount() async throws {
        let now = self.date("2026-12-11T18:00:00Z")
        let first = WorkBuddyCreditLedger(asOf: now, coveredFrom: now, events: [])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = QuotaSnapshotCache(fileURL: directory.appendingPathComponent("quota.json"))
        let provider = LedgerTestProvider(
            snapshot: self.snapshot(90, at: now.addingTimeInterval(-60)), ledger: .success(first))
        let model = self.model(provider: provider, cache: cache, now: now)
        await model.refreshQuota(for: .workbuddy)
        #expect(try await cache.loadQuotas()[.workbuddy]?.accountCredits?.ledger == first)

        await provider.setNext(self.snapshot(80, at: now), ledger: .failure(.authorizationRequired))
        await model.refreshQuota(for: .workbuddy)

        #expect(model.workBuddyCreditReading() == nil)
        #expect(model.quotaState(for: .workbuddy).errorMessage == WorkBuddyQuotaServiceError.authorizationRequired.localizedDescription)
        #expect(try await cache.loadQuotas()[.workbuddy] == nil)
    }

    @MainActor
    @Test("Restores only the ledger that belongs to the current authorized scope")
    func validatesCachedLedger() async throws {
        let now = self.date("2026-12-11T18:00:00Z")
        let ledger = WorkBuddyCreditLedger(asOf: now, coveredFrom: now, events: [])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = QuotaSnapshotCache(fileURL: directory.appendingPathComponent("quota.json"))
        let provider = LedgerTestProvider(snapshot: self.snapshot(90, at: now), ledger: .success(ledger))
        let model = self.model(provider: provider, cache: cache, now: now)
        await model.refreshQuota(for: .workbuddy)

        for matches in [true, false] {
            if !matches {
                await provider.setNext(
                    QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: now,
                                  accountCredits: WorkBuddyAccountCredits(remaining: 42, groups: [])),
                    ledger: .failure(.authorizationRequired))
            }
            let restarted = self.model(provider: provider, cache: cache, now: now)
            restarted.updateQuotaRefreshEnabled(false, for: .workbuddy)
            await restarted.start()
            #expect(restarted.quotaState(for: .workbuddy).value?.accountCredits?.ledger == (matches ? ledger : nil))
            #expect(try await cache.loadQuotas()[.workbuddy]?.accountCredits?.ledger == (matches ? ledger : nil))
            restarted.stop()
        }
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func event(_ at: String, _ charged: Double) -> WorkBuddyCreditEvent {
        WorkBuddyCreditEvent(at: self.date(at), charged: charged)
    }

    private func snapshot(_ balance: Double, at: Date) -> QuotaSnapshot {
        QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: at,
                      accountCredits: WorkBuddyAccountCredits(remaining: balance, groups: [], accountScope: self.accountScope))
    }

    @MainActor
    private func model(provider: LedgerTestProvider, cache: QuotaSnapshotCache?, now: Date) -> DashboardModel {
        DashboardModel(quotaService: provider, activityService: LedgerTestActivity(), cache: nil,
                       quotaCache: cache, quotaRefreshInterval: .seconds(300), activityRefreshInterval: .seconds(300),
                       statisticsTimeZone: .utc, sleep: { try await Task.sleep(for: $0) }, now: { now })
    }
}

private actor LedgerTestProvider: WorkBuddyCreditLedgerProviding {
    let platform = TokenPlatform.workbuddy
    private var snapshot: QuotaSnapshot
    private var ledger: Result<WorkBuddyCreditLedger, WorkBuddyQuotaServiceError>
    private var pauseFirstLedger: Bool
    private var ledgerPaused: CheckedContinuation<Void, Never>?
    private var waitingForPause: CheckedContinuation<Void, Never>?

    init(
        snapshot: QuotaSnapshot, ledger: Result<WorkBuddyCreditLedger, WorkBuddyQuotaServiceError>,
        pauseFirstLedger: Bool = false)
    {
        self.snapshot = snapshot
        self.ledger = ledger
        self.pauseFirstLedger = pauseFirstLedger
    }

    func setNext(_ snapshot: QuotaSnapshot, ledger: Result<WorkBuddyCreditLedger, WorkBuddyQuotaServiceError>) {
        self.snapshot = snapshot
        self.ledger = ledger
    }

    func fetchQuota() async throws -> QuotaSnapshot { self.snapshot }

    func currentAccountScope() async -> UUID? { self.snapshot.accountCredits?.accountScope }

    func fetchCreditLedger(asOf: Date, expectedAccountScope: UUID) async throws -> WorkBuddyCreditLedger {
        #expect(expectedAccountScope == self.snapshot.accountCredits?.accountScope)
        let ledger = self.ledger
        if self.pauseFirstLedger {
            self.pauseFirstLedger = false
            await withCheckedContinuation { continuation in
                self.ledgerPaused = continuation
                self.waitingForPause?.resume()
                self.waitingForPause = nil
            }
        }
        return try ledger.get()
    }

    func waitForFirstLedger() async {
        guard self.ledgerPaused == nil else { return }
        await withCheckedContinuation { self.waitingForPause = $0 }
    }

    func resumeFirstLedger() {
        self.ledgerPaused?.resume()
        self.ledgerPaused = nil
    }
}

private struct LedgerTestActivity: ActivityProviding {
    func fetchActivity(
        sinceWeeklyResetAt: Date?,
        statisticsTimeZone: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot
    {
        TestFixtures.activity()
    }
}

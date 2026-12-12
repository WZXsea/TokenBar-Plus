import Foundation
import Testing
@testable import TokenBarCore

@Suite("WorkBuddy credit samples")
struct WorkBuddyCreditPacingTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    @Test("Keeps the first sample through consumption and net additions")
    func tracksNetChanges() throws {
        let pacing = WorkBuddyCreditPacing(statisticsTimeZone: .utc, timeZone: self.utc)
        let now = self.date("2026-12-10T16:40:00Z")
        let initial = try #require(pacing.recording(
            self.snapshot(100, "2026-12-10T16:10:00Z"), after: nil))
        let lower = try #require(pacing.recording(
            self.snapshot(75, "2026-12-10T16:20:00Z"), after: initial))
        let higher = try #require(pacing.recording(
            self.snapshot(120, "2026-12-10T16:30:00Z"), after: lower))

        let first = try #require(pacing.reading(for: initial, at: now))
        let spent = try #require(pacing.reading(for: lower, at: now))
        let added = try #require(pacing.reading(for: higher, at: now))
        #expect(first.baselineAt == initial.updatedAt)
        #expect(spent.baseline == 100)
        #expect(spent.baselineAt == initial.updatedAt)
        #expect(spent.sampledAt == lower.updatedAt)
        #expect(spent.availableFraction == 0.75 && spent.spentFraction == 0.25)
        #expect(spent.netChange == -25)
        #expect(spent.isDecrease(from: first))
        #expect(!spent.isDecrease(from: spent))
        #expect(added.baseline == 100 && added.netChange == 20)
        #expect(added.availableFraction == 1 && added.spentFraction == 0)
        #expect(!added.isDecrease(from: spent))
        #expect(pacing.recording(self.snapshot(50, "2026-12-10T16:20:00Z"), after: higher) == nil)
        #expect(pacing.recording(self.snapshot(50, "2026-12-10T16:30:00Z"), after: higher) == nil)
    }

    @MainActor
    @Test("Authorization expiry supersedes a quota cache still loading on startup")
    func discardsCacheLoadingDuringAuthorizationFailure() async throws {
        let now = self.date("2026-12-10T17:00:00Z")
        let cache = CreditSampleCache(
            snapshots: [.workbuddy: self.snapshot(150, "2026-12-10T16:00:00Z")], pauseFirstLoad: true)
        let provider = CreditSampleProvider()
        await provider.setNext(.failure(.authorizationRequired))
        let model = self.makeModel(provider: provider, cache: cache, now: now)
        let startup = Task { await model.start() }
        await cache.waitForPausedLoad()

        await model.refreshQuota(for: .workbuddy)
        await cache.resumeLoad()
        await startup.value
        defer { model.stop() }

        #expect(model.workBuddyCreditReading() == nil)
        #expect(model.quotaState(for: .workbuddy).errorMessage == WorkBuddyQuotaServiceError.authorizationRequired.localizedDescription)
        #expect(try await cache.loadQuotas()[.workbuddy] == nil)
    }

    @Test("Zero over zero leaves the hourglass empty")
    func zeroBaseline() throws {
        let pacing = WorkBuddyCreditPacing(statisticsTimeZone: .utc, timeZone: self.utc)
        let zero = try #require(pacing.recording(
            self.snapshot(0, "2026-12-10T16:10:00Z"), after: nil))
        let added = try #require(pacing.recording(
            self.snapshot(12, "2026-12-10T16:20:00Z"), after: zero))
        let empty = try #require(pacing.reading(for: zero, at: added.updatedAt))
        let filled = try #require(pacing.reading(for: added, at: added.updatedAt))

        #expect(empty.availableFraction == 0 && empty.spentFraction == 0 && empty.netChange == 0)
        #expect(filled.availableFraction == 1 && filled.spentFraction == 0 && filled.netChange == 12)
    }

    @Test("Statistics midnight and timezone changes select a new baseline")
    func distinguishesDaysAndTimeZones() throws {
        let utcPacing = WorkBuddyCreditPacing(statisticsTimeZone: .utc, timeZone: self.utc)
        let localPacing = WorkBuddyCreditPacing(statisticsTimeZone: .local, timeZone: self.shanghai)
        let preMidnight = self.snapshot(100, "2026-12-10T15:55:00Z")
        let postMidnight = self.snapshot(80, "2026-12-10T16:05:00Z")
        let utcInitial = try #require(utcPacing.recording(preMidnight, after: nil))
        let localInitial = try #require(localPacing.recording(preMidnight, after: nil))
        let utcCurrent = try #require(utcPacing.recording(postMidnight, after: utcInitial))
        let localCurrent = try #require(localPacing.recording(postMidnight, after: localInitial))

        #expect(utcPacing.reading(for: utcCurrent, at: postMidnight.updatedAt)?.baseline == 100)
        #expect(localPacing.reading(for: localInitial, at: postMidnight.updatedAt)?.isCurrentDay == false)
        let oldReading = try #require(localPacing.reading(for: localInitial, at: preMidnight.updatedAt))
        let newReading = try #require(localPacing.reading(for: localCurrent, at: postMidnight.updatedAt))
        #expect(newReading.baseline == 80 && newReading.isCurrentDay)
        #expect(!newReading.isDecrease(from: oldReading))

        let localUTC = WorkBuddyCreditPacing(statisticsTimeZone: .local, timeZone: self.utc)
        #expect(localUTC.reading(for: utcInitial, at: postMidnight.updatedAt)?.isCurrentDay == false)
        #expect(localUTC.recording(postMidnight, after: utcInitial)?.workBuddyCreditBaseline?.balance == 80)
        #expect(localUTC.reading(for: localCurrent, at: postMidnight.updatedAt)?.isCurrentDay == false)
        #expect(utcPacing.reading(for: utcCurrent, at: self.date("2026-12-11T00:00:00Z"))?.isCurrentDay == false)
    }

    @MainActor
    @Test("Migrates a legacy quota cache and starts a fresh baseline for an unverified account")
    func restoresAndPersistsBaseline() async throws {
        let legacy = try JSONDecoder().decode(
            QuotaSnapshot.self,
            from: Data(#"{"updatedAt":819559800,"accountCredits":{"remaining":115,"groups":[]}}"#.utf8))
        let firstSample = legacy.updatedAt
        let secondSample = firstSample.addingTimeInterval(60)
        let now = secondSample.addingTimeInterval(60)
        let cache = CreditSampleCache(snapshots: [.workbuddy: legacy])
        let provider = CreditSampleProvider()
        let model = self.makeModel(provider: provider, cache: cache, now: now)
        #expect(legacy.workBuddyCreditBaseline == nil)
        model.updateQuotaRefreshEnabled(false, for: .workbuddy)
        await model.start()
        defer { model.stop() }
        #expect(model.workBuddyCreditReading()?.baselineAt == firstSample)
        #expect(model.workBuddyCreditReading()?.isCurrentDay == true)
        #expect(try await cache.loadQuotas()[.workbuddy]?.workBuddyCreditBaseline?.sampledAt == firstSample)

        model.updateQuotaRefreshEnabled(true, for: .workbuddy)
        await provider.setNext(.success(self.snapshot(90, at: secondSample)))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.netChange == 0)
        #expect(model.workBuddyCreditReading()?.baselineAt == secondSample)

        let restarted = self.makeModel(provider: provider, cache: cache, now: now)
        restarted.updateQuotaRefreshEnabled(false, for: .workbuddy)
        await restarted.start()
        defer { restarted.stop() }
        #expect(restarted.workBuddyCreditReading() == model.workBuddyCreditReading())
    }

    @MainActor
    @Test("Discards balances on account clear and expired authorization")
    func discardsPriorAccount() async throws {
        let now = self.date("2026-12-10T17:00:00Z")
        let cache = CreditSampleCache(snapshots: [:])
        let provider = CreditSampleProvider()
        let model = self.makeModel(provider: provider, cache: cache, now: now)
        await provider.setNext(.success(self.snapshot(120, "2026-12-10T16:00:00Z")))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.baseline == 120)

        await model.clearQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading() == nil)
        #expect(try await cache.loadQuotas()[.workbuddy] == nil)
        await provider.setNext(.success(self.snapshot(90, "2026-12-10T16:15:00Z")))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.baseline == 90)

        await provider.setNext(.failure(.requestUnavailable))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.balance == 90)
        await provider.setNext(.failure(.authorizationRequired))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading() == nil)
        #expect(try await cache.loadQuotas()[.workbuddy] == nil)

        await provider.setNext(.success(self.snapshot(60, "2026-12-10T16:30:00Z")))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.baseline == 60)
        #expect(model.updateStatisticsTimeZone(.local))
        #expect(model.workBuddyCreditReading()?.isCurrentDay == false)
        await provider.setNext(.success(self.snapshot(55, "2026-12-10T16:40:00Z")))
        await model.refreshQuota(for: .workbuddy)
        #expect(model.workBuddyCreditReading()?.baseline == 55)
    }

    @Test("Merges the official model-exclusive credit group with its expiration")
    func mergesModelExclusiveGroup() throws {
        let source = Data("""
        {
          "remaining": 50,
          "groups": [{"kind":"model_exclusive","remaining":50}],
          "displayedGroups": [{"name":"模型专属积分","date":"到期时间 2026/12/11 00:00:00","remaining":50}]
        }
        """.utf8)
        let portal = try JSONDecoder().decode(WorkBuddyPortalSummary.self, from: source)
        let snapshot = try portal.snapshot(at: self.date("2026-12-10T15:00:00Z"))
        #expect(snapshot.accountCredits?.groups == [
            WorkBuddyCreditGroup(name: "模型专属积分", remaining: 50,
                                 expiresAt: self.date("2026-12-10T16:00:00Z"), dateLabel: "到期"),
        ])
    }

    private func snapshot(_ balance: Double, _ at: String) -> QuotaSnapshot {
        self.snapshot(balance, at: self.date(at))
    }

    private func snapshot(_ balance: Double, at: Date) -> QuotaSnapshot {
        QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: at,
                      accountCredits: WorkBuddyAccountCredits(remaining: balance, groups: []))
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    @MainActor
    private func makeModel(
        provider: CreditSampleProvider,
        cache: CreditSampleCache,
        now: Date) -> DashboardModel
    {
        DashboardModel(quotaService: provider, activityService: CreditSampleActivity(),
                       cache: nil, quotaCache: cache, quotaRefreshInterval: .seconds(300),
                       activityRefreshInterval: .seconds(300), statisticsTimeZone: .utc,
                       sleep: { try await Task.sleep(for: $0) }, now: { now })
    }
}

private actor CreditSampleProvider: QuotaProviding {
    let platform = TokenPlatform.workbuddy
    private var next: Result<QuotaSnapshot, WorkBuddyQuotaServiceError> = .failure(.requestUnavailable)

    func setNext(_ next: Result<QuotaSnapshot, WorkBuddyQuotaServiceError>) { self.next = next }

    func fetchQuota() async throws -> QuotaSnapshot { try self.next.get() }
}

private struct CreditSampleActivity: ActivityProviding {
    func fetchActivity(
        sinceWeeklyResetAt: Date?,
        statisticsTimeZone: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot
    {
        TestFixtures.activity()
    }
}

private actor CreditSampleCache: QuotaSnapshotCaching {
    private var data: Data
    private var pauseFirstLoad: Bool
    private var loading: CheckedContinuation<Void, Never>?
    private var loadStarted: CheckedContinuation<Void, Never>?

    init(snapshots: [TokenPlatform: QuotaSnapshot], pauseFirstLoad: Bool = false) {
        self.data = try! JSONEncoder().encode(snapshots)
        self.pauseFirstLoad = pauseFirstLoad
    }

    func loadQuotas() async throws -> [TokenPlatform: QuotaSnapshot] {
        let data = self.data
        if self.pauseFirstLoad {
            self.pauseFirstLoad = false
            await withCheckedContinuation { continuation in
                self.loading = continuation
                self.loadStarted?.resume()
                self.loadStarted = nil
            }
        }
        return try JSONDecoder().decode([TokenPlatform: QuotaSnapshot].self, from: data)
    }

    func saveQuotas(_ snapshots: [TokenPlatform: QuotaSnapshot]) async throws {
        self.data = try JSONEncoder().encode(snapshots)
    }

    func waitForPausedLoad() async {
        guard self.loading == nil else { return }
        await withCheckedContinuation { self.loadStarted = $0 }
    }

    func resumeLoad() {
        self.loading?.resume()
        self.loading = nil
    }
}

import Foundation
import Testing
@testable import TokenBarCore

private struct StubRateLimitsRequester: CodexRateLimitsRequesting {
    let result: Result<Data, any Error & Sendable>
    func fetchRateLimitsResult() async throws -> Data { try self.result.get() }
}

@Suite("Quota source and cache contracts")
struct EssentialQuotaTests {
    @Test("classifies reversed app-server windows by duration")
    func classifiesReversedWindows() async throws {
        let requester = StubRateLimitsRequester(result: .success(Data(
            """
            {
              "rateLimits": {
                "primary": {
                  "usedPercent": 3,
                  "windowDurationMins": 10080,
                  "resetsAt": 1800597600
                },
                "secondary": {
                  "usedPercent": 40,
                  "windowDurationMins": 300,
                  "resetsAt": 1800000300
                }
              }
            }
            """.utf8)))

        let snapshot = try await CodexAppServerQuotaClient(requester: requester).fetchQuota()

        #expect(snapshot.session?.usedPercent == 40)
        #expect(snapshot.session?.windowMinutes == 300)
        #expect(snapshot.weekly?.usedPercent == 3)
        #expect(snapshot.weekly?.windowMinutes == 10_080)
    }

    @Test("classifies a lone primary seven-day window as weekly")
    func classifiesPrimaryWeeklyOnly() async throws {
        let requester = StubRateLimitsRequester(result: .success(Data(
            """
            {
              "rateLimits": {
                "primary": {
                  "usedPercent": 3,
                  "windowDurationMins": 10080,
                  "resetsAt": 1800597600
                },
                "secondary": null
              }
            }
            """.utf8)))

        let snapshot = try await CodexAppServerQuotaClient(requester: requester).fetchQuota()

        #expect(snapshot.session == nil)
        #expect(snapshot.weekly?.usedPercent == 3)
        #expect(snapshot.weekly?.remainingPercent == 97)
        #expect(snapshot.weekly?.windowMinutes == 10_080)
        #expect(snapshot.weekly?.resetsAt == Date(timeIntervalSince1970: 1_800_597_600))
    }

    @Test("recovers plan metadata from quota error bodies")
    func recoversPlanType() async throws {
        let message = """
        decode error; body={"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":35,"limit_window_seconds":604800}}}
        """
        let requester = StubRateLimitsRequester(result: .failure(CodexAppServerError.requestFailed(message)))
        let snapshot = try await CodexAppServerQuotaClient(requester: requester).fetchQuota()
        #expect(snapshot.planType == "pro")
        #expect(snapshot.session == nil)
        #expect(snapshot.weekly?.usedPercent == 35)
    }

    @Test("legacy quota caches decode without a plan")
    func legacyCache() throws {
        let data = Data(#"{"updatedAt":0,"weekly":{"usedPercent":35,"windowMinutes":10080}}"#.utf8)
        let decoded = try JSONDecoder().decode(QuotaSnapshot.self, from: data)
        #expect(decoded.planType == nil)
        #expect(decoded.planDisplayName == nil)
        #expect(decoded.weekly?.usedPercent == 35)
    }

    @Test("plan metadata survives cache encoding")
    func roundTrip() throws {
        let snapshot = QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil,
                                     updatedAt: Date(), planType: "pro")
        let restored = try JSONDecoder().decode(QuotaSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(restored == snapshot)
    }

    @Test("reads Antigravity quota and adds the account tier when available", arguments: [true, false])
    func antigravityQuotaAuthentication(tokenInProcess: Bool) async throws {
        let currentToken = UUID().uuidString.lowercased()
        let legacyToken = UUID().uuidString.lowercased()
        let service = AntigravityQuotaService(
            loadMainLog: { Data("Starting Antigravity --csrf_token \(legacyToken) --standalone".utf8) },
            loadServerLog: {
                Data("""
                Language server listening on random port at 53058 for HTTPS (gRPC)
                Language server listening on random port at 53059 for HTTP
                """.utf8)
            },
            loadServerArguments: { port in
                #expect(port == 53059)
                return Data((tokenInProcess ? "language_server --csrf_token=\(currentToken)" : "language_server").utf8)
            },
            send: { request in
                let url = try #require(request.url)
                #expect(url.host == "127.0.0.1")
                #expect(url.port == 53059)
                #expect(request.value(forHTTPHeaderField: "x-codeium-csrf-token") ==
                        (tokenInProcess ? currentToken : legacyToken))
                if url.lastPathComponent == "GetUserStatus" {
                    let status = try #require(HTTPURLResponse(
                        url: url, statusCode: tokenInProcess ? 200 : 404, httpVersion: nil, headerFields: nil))
                    let body = Data("""
                    {"userStatus":{"userTier":{"id":"g1-pro-tier","name":"Google AI Pro"},
                    "planStatus":{"planInfo":{"planName":"Pro"}}}}
                    """.utf8)
                    return (body, status)
                }
                #expect(url.lastPathComponent == "RetrieveUserQuotaSummary")
                let body = Data("""
                {"response":{"groups":[{"buckets":[
                    {"window":"5h","remainingFraction":0.75},
                    {"window":"weekly","remainingFraction":0.50}
                ]}]}}
                """.utf8)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (body, response)
            })

        let snapshot = try await service.fetchQuota()
        #expect(snapshot.session?.remainingPercent == 75)
        #expect(snapshot.weekly?.remainingPercent == 50)
        #expect(snapshot.planType == (tokenInProcess ? "Google AI Pro" : nil))
    }

    @Test("reads desktop Hub quota after skipping a stale registration")
    func antigravityDesktopHubQuota() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let liveFile = directory.appendingPathComponent("hub_live.json")
        let staleFile = directory.appendingPathComponent("hub_stale.json")
        try Data(#"{"pid":42,"httpPort":53059,"csrfToken":"live-token"}"#.utf8).write(to: liveFile)
        try Data(#"{"pid":41,"httpPort":53059,"csrfToken":"stale-token"}"#.utf8).write(to: staleFile)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: liveFile.path)

        let service = AntigravityQuotaService(
            loadMainLog: { throw AntigravityQuotaServiceError.logUnavailable },
            loadServerLog: { throw AntigravityQuotaServiceError.logUnavailable },
            loadServerArguments: { _ in throw AntigravityQuotaServiceError.serverUnavailable },
            send: { request in
                let url = try #require(request.url)
                #expect(url.host == "127.0.0.1")
                #expect(url.port == 53059)
                #expect(request.value(forHTTPHeaderField: "x-codeium-csrf-token") == "live-token")
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                if url.lastPathComponent == "GetUserStatus" {
                    return (Data(#"{"userStatus":{"userTier":{"name":"Google AI Pro"}}}"#.utf8), response)
                }
                #expect(url.lastPathComponent == "RetrieveUserQuotaSummary")
                let quota = Data("""
                {"response":{"groups":[{"buckets":[
                    {"window":"5h","remainingFraction":0.75,"resetTime":"2026-11-26T11:22:00Z"},
                    {"window":"weekly","remainingFraction":0.50,"resetTime":"2026-12-01T02:46:00Z"}
                ]}]}}
                """.utf8)
                return (quota, response)
            },
            loadDesktopHubs: {
                let hubs = AntigravityQuotaService.desktopHubs(in: directory)
                #expect(hubs.map(\.pid) == [41, 42])
                return hubs
            },
            validateDesktopHub: { hub in
                guard hub.pid == 42 else { throw AntigravityQuotaServiceError.serverUnavailable }
            })

        let snapshot = try await service.fetchQuota()
        #expect(snapshot.origin == .liveProvider)
        #expect(snapshot.planType == "Google AI Pro")
        #expect(snapshot.session?.remainingPercent == 75)
        #expect(snapshot.weekly?.remainingPercent == 50)
        #expect(snapshot.session?.resetsAt == ISO8601DateFormatter().date(from: "2026-11-26T11:22:00Z"))
        #expect(snapshot.weekly?.resetsAt == ISO8601DateFormatter().date(from: "2026-12-01T02:46:00Z"))
    }

    @Test("distinguishes missing Antigravity quota authentication from an offline server")
    func antigravityMissingQuotaAuthentication() async {
        let service = AntigravityQuotaService(
            loadMainLog: { Data("Antigravity started".utf8) },
            loadServerLog: { Data("Language server listening on random port at 53059 for HTTP".utf8) },
            loadServerArguments: { _ in Data("language_server --standalone".utf8) },
            send: { _ in
                Issue.record("A quota request needs local authentication")
                throw AntigravityQuotaServiceError.invalidResponse
            })

        do {
            _ = try await service.fetchQuota()
            Issue.record("Expected an authentication error")
        } catch {
            #expect(error.localizedDescription == "Antigravity 正在运行，但额度查询缺少本地校验信息。")
        }
    }

    @Test("Antigravity can use a fresh CLI sample when desktop quota is unavailable")
    func antigravityFallsBackToCLIQuota() async throws {
        let sampleTime = Date(timeIntervalSince1970: 1_800_000_000)
        let service = AntigravityQuotaService(
            loadMainLog: { throw AntigravityQuotaServiceError.logUnavailable },
            loadServerLog: { throw AntigravityQuotaServiceError.logUnavailable },
            loadServerArguments: { _ in Data() },
            send: { _ in throw AntigravityQuotaServiceError.invalidResponse },
            loadCLIQuota: {
                Data("""
                {"observed_at":1800000000,"plan_tier":"Pro",
                 "quota":{"gemini-weekly":{"remaining_fraction":0.75}}}
                """.utf8)
            },
            now: { sampleTime.addingTimeInterval(10) })

        let snapshot = try await service.fetchQuota()
        #expect(snapshot.origin == .antigravityCLI)
        #expect(snapshot.updatedAt == sampleTime)
        #expect(snapshot.weekly?.remainingPercent == 75)
    }
}

@Suite("Weekly reset tracking")
struct EssentialWeeklyUsageTests {
    @Test("small reset timestamp drift preserves the cycle and observed daily usage")
    func preservesCycleAcrossResetTimestampDrift() throws {
        let first = self.snapshot(usedPercent: 30, offset: 86_400)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: first))
            .recording(self.snapshot(usedPercent: 51, offset: 86_700))
            .recording(self.snapshot(
                usedPercent: 51,
                offset: 86_800,
                windowStart: self.windowStart.addingTimeInterval(2)))
            .recording(self.snapshot(
                usedPercent: 52,
                offset: 86_900,
                windowStart: self.windowStart.addingTimeInterval(-3)))

        #expect(history.baselines.count == 1)
        #expect(history.increments.map(\.usedPercentagePoints) == [21, 1])
        #expect(history.highWaterUsedPercent == 52)
        #expect(history.usage(on: "2026-08-18", statisticsTimeZone: .utc)?.usedPercentagePoints == 22)
        #expect(history.validated() != nil)
    }

    @Test("an early real reset starts a new baseline")
    func earlyResetCreatesBaseline() throws {
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: self.snapshot(
            usedPercent: 40,
            offset: 86_400)))
            .recording(self.snapshot(usedPercent: 50, offset: 86_500))
        let reset = history.recording(self.snapshot(
            usedPercent: 2,
            offset: 60,
            windowStart: self.windowStart.addingTimeInterval(86_600)))

        #expect(reset.baselines.map(\.usedPercent) == [40, 2])
        #expect(reset.highWaterUsedPercent == 2)
        #expect(reset.increments.map(\.usedPercentagePoints) == [10])
        #expect(reset.validated() != nil)
    }
    private let windowStart: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.date(from: DateComponents(year: 2026, month: 8, day: 17))!
    }()


    private func snapshot(
        usedPercent: Double,
        offset: TimeInterval,
        windowStart: Date? = nil) -> QuotaSnapshot
    {
        let windowStart = windowStart ?? self.windowStart
        return QuotaSnapshot(
            session: nil,
            weekly: QuotaWindowSnapshot(
                usedPercent: usedPercent,
                windowMinutes: 10_080,
                resetsAt: windowStart.addingTimeInterval(7 * 86_400)),
            resetCredits: nil,
            updatedAt: windowStart.addingTimeInterval(offset))
    }
}

@Suite("Daily quota attribution")
struct EssentialQuotaDayTests {
    @Test("first observation day is partial and baseline stays unattributed")
    func partialFirstDay() throws {
        let first = snapshot(20, hour: 49)
        let last = snapshot(23, hour: 50)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: first)).recording(last)
        let result = breakdown(last, history: history, hour: 51)
        #expect(result.todayUsedPercentagePoints == 3)
        #expect(result.todayIsPartial)
        #expect(result.yesterdayUsedPercentagePoints == nil)
        #expect(result.earlierUsedPercentagePoints == 20)
        #expect(result.unattributedUsedPercentagePoints == 20)
        #expect(result.days == [WeeklyQuotaDailyUsage(
            date: "2026-08-19", usedPercentagePoints: 3, isPartial: true)])
        #expect(result.statisticsDays.map(\.date) == [
            "2026-08-13", "2026-08-14", "2026-08-15", "2026-08-16", "2026-08-17", "2026-08-18", "2026-08-19",
        ])
        #expect(result.statisticsDays.map(\.usedPercentagePoints) == [0, 0, 0, 0, nil, nil, 3])
        #expect(result.statisticsDays.last?.isPartial == true)
    }

    @Test("legacy duplicate baselines preserve today's observed usage")
    func recoversContinuousLegacyBaselines() throws {
        let first = snapshot(30, hour: 49)
        let current = snapshot(51, hour: 52)
        let initial = try #require(WeeklyQuotaUsageHistory.starting(with: first))
        let history = WeeklyQuotaUsageHistory(
            currentWindowStart: initial.currentWindowStart,
            currentWindowEnd: initial.currentWindowEnd,
            lastSampledAt: current.updatedAt,
            highWaterUsedPercent: 51,
            baselines: initial.baselines + [
                WeeklyQuotaTrackingBaseline(sampledAt: snapshot(51, hour: 51).updatedAt, usedPercent: 51),
                WeeklyQuotaTrackingBaseline(sampledAt: current.updatedAt, usedPercent: 51),
            ],
            increments: [WeeklyQuotaUsageIncrement(
                sampledAt: snapshot(51, hour: 50).updatedAt, usedPercentagePoints: 21)])
        let result = breakdown(current, history: history, hour: 53)
        #expect(result.todayUsedPercentagePoints == 21)
        #expect(result.earlierUsedPercentagePoints == 30)
        #expect(result.unattributedUsedPercentagePoints == 30)
        #expect(result.days.map(\.usedPercentagePoints) == [21])
        #expect(result.todayIsPartial)
        #expect(!result.wasAdjustedForQuotaCorrection)
        // Recovery is a presentation operation; the stored evidence remains intact.
        #expect(history.baselines.count == 3)
        let later = snapshot(53, hour: 53)
        #expect(breakdown(later, history: history.recording(later), hour: 54)
            .todayUsedPercentagePoints == 23)
    }

    @Test("attributes positive observations by date and reconciles to the provider's remaining quota")
    func positiveUsageAcrossDays() throws {
        let current = snapshot(38, hour: 98)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: snapshot(10, hour: 6)))
            .recording(snapshot(12, hour: 8))
            .recording(snapshot(15, hour: 12))
            .recording(snapshot(23, hour: 50))
            .recording(snapshot(23, hour: 74))
            .recording(current)
        let result = breakdown(current, history: history, hour: 99)

        #expect(result.days.map(\.date) == ["2026-08-17", "2026-08-19", "2026-08-21"])
        #expect(result.days.map(\.usedPercentagePoints) == [5, 8, 15])
        #expect(result.days.map(\.isPartial) == [true, false, false])
        #expect(result.unattributedUsedPercentagePoints == 10)
        #expect(result.todayDateKey == "2026-08-21")
        #expect(result.todayUsedPercentagePoints == 15)
        #expect(result.yesterdayUsedPercentagePoints == 0)
        #expect(result.earlierUsedPercentagePoints == 23)
        #expect(result.statisticsDays.map(\.usedPercentagePoints) == [0, 0, 5, 0, 8, 0, 15])
        let attributed = result.days.reduce(0) { $0 + $1.usedPercentagePoints }
        #expect(100 - attributed - result.unattributedUsedPercentagePoints == current.weekly?.remainingPercent)
    }

    @Test("keeps a partial eighth date in observed usage while showing seven calendar days")
    func keepsTheEighthDateInObservedUsage() throws {
        let cycleStart = start.addingTimeInterval(4 * 3_600)
        let first = snapshot(0, hour: 1, cycleStart: cycleStart)
        let current = snapshot(7, hour: 166, cycleStart: cycleStart)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: first))
            .recording(snapshot(5, hour: 2, cycleStart: cycleStart))
            .recording(current)
        let result = breakdown(current, history: history, hour: 171)

        #expect(result.days.map(\.date) == ["2026-08-17", "2026-08-24"])
        #expect(result.days.map(\.usedPercentagePoints) == [5, 2])
        #expect(result.unattributedUsedPercentagePoints == 0)
        #expect(result.statisticsDays.count == 7)
        #expect(result.statisticsDays.first?.date == "2026-08-18")
        #expect(result.statisticsDays.last?.date == "2026-08-24")
        #expect(result.statisticsDays.map(\.usedPercentagePoints) == [0, 0, 0, 0, 0, 0, 2])
    }

    @Test("distinguishes confirmed zero, unobserved dates and a partial day with no measured increase")
    func distinguishesZerosFromMissingObservations() throws {
        let current = snapshot(20, hour: 25)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: current))
        let partial = breakdown(current, history: history, hour: 26)
        #expect(partial.statisticsDays.map(\.usedPercentagePoints) == [0, 0, 0, 0, 0, nil, nil])
        #expect(partial.statisticsDays.last?.isPartial == true)

        let zero = snapshot(0, hour: 25)
        let staleZero = breakdown(zero, history: nil, hour: 49)
        #expect(staleZero.statisticsDays.map(\.usedPercentagePoints) == [0, 0, 0, 0, 0, 0, nil])
        #expect(breakdown(current, history: nil, hour: 49).statisticsDays.map(\.usedPercentagePoints)
            == [0, 0, 0, 0, nil, nil, nil])
        #expect(breakdown(current, history: history, hour: 168).statisticsDays.allSatisfy {
            $0.usedPercentagePoints == nil
        })
    }

    @Test("excludes observations from a previous cycle even when both cycles share a date")
    func excludesPreviousCycle() throws {
        let newStart = start.addingTimeInterval(58 * 3_600)
        let current = snapshot(8, hour: 2, cycleStart: newStart)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: snapshot(30, hour: 44)))
            .recording(snapshot(45, hour: 55))
            .recording(snapshot(3, hour: 1, cycleStart: newStart))
            .recording(current)
        let result = breakdown(current, history: history, hour: 61)

        #expect(result.days == [WeeklyQuotaDailyUsage(
            date: "2026-08-19", usedPercentagePoints: 5, isPartial: true)])
        #expect(result.unattributedUsedPercentagePoints == 3)
        #expect(result.todayUsedPercentagePoints == 5)
        #expect(result.yesterdayUsedPercentagePoints == nil)
    }

    @Test("applies a quota correction to every observed date and to the unattributed balance")
    func adjustsObservedDaysForCorrection() throws {
        let corrected = snapshot(25, hour: 51)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: snapshot(20, hour: 4)))
            .recording(snapshot(30, hour: 6))
            .recording(snapshot(50, hour: 28))
            .recording(corrected)
        let result = breakdown(corrected, history: history, hour: 52)

        #expect(result.days.map(\.date) == ["2026-08-17", "2026-08-18"])
        #expect(result.days.map(\.usedPercentagePoints) == [5, 10])
        #expect(result.unattributedUsedPercentagePoints == 10)
        #expect(result.todayUsedPercentagePoints == 0)
        #expect(result.yesterdayUsedPercentagePoints == 10)
        #expect(result.wasAdjustedForQuotaCorrection)

        let zero = snapshot(0, hour: 52)
        let cleared = breakdown(zero, history: history.recording(zero), hour: 53)
        #expect(cleared.days.isEmpty)
        #expect(cleared.unattributedUsedPercentagePoints == 0)
        #expect(cleared.wasAdjustedForQuotaCorrection)
    }

    @Test("uses the snapshot as the observation cutoff and leaves unobserved usage unattributed")
    func respectsObservationCutoff() throws {
        let current = snapshot(20, hour: 25)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: snapshot(3, hour: 0)))
            .recording(snapshot(10, hour: 21))
        let newerHistory = history.recording(snapshot(25, hour: 50))
        for evidence in [history, newerHistory] {
            let result = breakdown(current, history: evidence, hour: 49)
            #expect(result.days == [WeeklyQuotaDailyUsage(
                date: "2026-08-17", usedPercentagePoints: 7, isPartial: true)])
            #expect(result.unattributedUsedPercentagePoints == 13)
        }

        for noAttribution in [
            breakdown(current, history: nil, hour: 49),
            breakdown(current, history: newerHistory, hour: 24),
            breakdown(current, history: newerHistory, hour: 168),
        ] {
            #expect(noAttribution.days.isEmpty)
            #expect(noAttribution.unattributedUsedPercentagePoints == 20)
            #expect(noAttribution.todayUsedPercentagePoints == nil)
        }
    }

    @Test("groups midnight observations and labels today using the same statistics time zone")
    func usesStatisticsTimeZoneAcrossMidnight() throws {
        let current = snapshot(15, hour: 16)
        let history = try #require(WeeklyQuotaUsageHistory.starting(with: snapshot(2, hour: 15)))
            .recording(snapshot(5, hour: 15.5))
            .recording(current)
        let utc = breakdown(current, history: history, hour: 17)
        let east = WeeklyQuotaDayBreakdown(
            snapshot: current, history: history, at: start.addingTimeInterval(17 * 3_600),
            timeZone: TimeZone(secondsFromGMT: 8 * 3_600)!)

        #expect(utc.todayDateKey == "2026-08-17")
        #expect(utc.days == [WeeklyQuotaDailyUsage(
            date: "2026-08-17", usedPercentagePoints: 13, isPartial: true)])
        #expect(east.todayDateKey == "2026-08-18")
        #expect(east.days == [
            WeeklyQuotaDailyUsage(date: "2026-08-17", usedPercentagePoints: 3, isPartial: true),
            WeeklyQuotaDailyUsage(date: "2026-08-18", usedPercentagePoints: 10, isPartial: false),
        ])
        #expect(east.todayUsedPercentagePoints == 10)
        #expect(east.yesterdayUsedPercentagePoints == 3)
        #expect(east.yesterdayIsPartial)
    }

    private let start = Date(timeIntervalSince1970: 1_786_924_800)

    private func snapshot(_ used: Double, hour: Double, cycleStart: Date? = nil) -> QuotaSnapshot {
        let base = cycleStart ?? start
        return QuotaSnapshot(
            session: nil,
            weekly: QuotaWindowSnapshot(
                usedPercent: used, windowMinutes: 10_080,
                resetsAt: base.addingTimeInterval(168 * 3_600)),
            resetCredits: nil, updatedAt: base.addingTimeInterval(hour * 3_600))
    }

    private func breakdown(
        _ snapshot: QuotaSnapshot, history: WeeklyQuotaUsageHistory?, hour: Double) -> WeeklyQuotaDayBreakdown
    {
        WeeklyQuotaDayBreakdown(
            snapshot: snapshot, history: history, at: start.addingTimeInterval(hour * 3_600),
            statisticsTimeZone: .utc)
    }
}

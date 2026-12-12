#if DEBUG
import AppKit
import Foundation
import SwiftUI
import TokenBarCore

struct DemoQuotaProvider: QuotaProviding {
    let platform = TokenPlatform.codex

    func fetchQuota() async throws -> QuotaSnapshot {
        let now = Date()
        let showsQuotaDays = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_QUOTA_DAYS"] == "1"
        var object: [String: Any] = [
            "session": [
                "usedPercent": showsQuotaDays ? 4 : 37,
                "windowMinutes": 300,
                "resetsAt": now.addingTimeInterval(2.4 * 3600).timeIntervalSinceReferenceDate,
            ],
            "weekly": [
                "usedPercent": showsQuotaDays ? 61 : 31,
                "windowMinutes": 10_080,
                "resetsAt": now.addingTimeInterval((showsQuotaDays ? 4.375 : 3.2) * 86_400).timeIntervalSinceReferenceDate,
            ],
            "resetCredits": [
                "availableCount": 2,
                "nextExpiresAt": now.addingTimeInterval(5 * 86_400).timeIntervalSinceReferenceDate,
                "serverAvailableCount": 2,
                "credits": [
                    ["status": "available", "expiresAt": now.addingTimeInterval(5 * 86_400).timeIntervalSinceReferenceDate],
                    ["status": "available", "expiresAt": now.addingTimeInterval(6 * 86_400).timeIntervalSinceReferenceDate],
                    ["status": "redeemed", "expiresAt": now.addingTimeInterval(-86_400).timeIntervalSinceReferenceDate],
                    ["status": "available", "expiresAt": now.addingTimeInterval(-2 * 86_400).timeIntervalSinceReferenceDate],
                    ["status": "future-status", "expiresAt": NSNull()],
                ],
            ],
            "updatedAt": now.timeIntervalSinceReferenceDate,
        ]
        if let plan = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_PLAN"] {
            object["planType"] = plan
            if ["pro", "prolite", "pro_lite", "pro-lite"].contains(plan.lowercased()) {
                object.removeValue(forKey: "session")
            }
        }
        return try JSONDecoder().decode(QuotaSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

struct DemoQuotaDayHistoryCache: WeeklyQuotaUsageCaching {
    func loadWeeklyQuotaUsage() async throws -> [TokenPlatform: WeeklyQuotaUsageHistory] {
        let quota = try await DemoQuotaProvider().fetchQuota()
        guard let weekly = quota.weekly else { return [:] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let today = calendar.startOfDay(for: quota.updatedAt)
        func sample(_ used: Double, at date: Date) -> QuotaSnapshot {
            QuotaSnapshot(session: nil,
                weekly: QuotaWindowSnapshot(usedPercent: used, windowMinutes: weekly.windowMinutes, resetsAt: weekly.resetsAt),
                resetCredits: nil, updatedAt: date)
        }
        guard let end = weekly.resetsAt, let minutes = weekly.windowMinutes else { return [:] }
        let start = end.addingTimeInterval(-Double(minutes) * 60)
        guard var history = WeeklyQuotaUsageHistory.starting(with: sample(0, at: start.addingTimeInterval(1))) else { return [:] }
        history = history.recording(sample(13, at: start.addingTimeInterval(10)))
        history = history.recording(sample(30, at: today.addingTimeInterval(-2 * 86_400 + 82_800)))
        history = history.recording(sample(45, at: today.addingTimeInterval(-86_400 + 43_200)))
        return [.codex: history.recording(sample(weekly.usedPercent, at: quota.updatedAt.addingTimeInterval(-1)))]
    }
    func saveWeeklyQuotaUsage(_ histories: [TokenPlatform: WeeklyQuotaUsageHistory]) async throws {}
}

struct DemoClaudeQuotaProvider: QuotaProviding {
    let platform = TokenPlatform.claude

    func fetchQuota() async throws -> QuotaSnapshot {
        let now = Date()
        let object: [String: Any] = [
            "session": [
                "usedPercent": 54,
                "windowMinutes": 300,
                "resetsAt": now.addingTimeInterval(1.6 * 3600).timeIntervalSinceReferenceDate,
            ],
            "weekly": [
                "usedPercent": 46,
                "windowMinutes": 10_080,
                "resetsAt": now.addingTimeInterval(5.1 * 86_400).timeIntervalSinceReferenceDate,
            ],
            "updatedAt": now.timeIntervalSinceReferenceDate,
        ]
        return try JSONDecoder().decode(
            QuotaSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }
}

struct DemoGrokQuotaProvider: QuotaProviding {
    let platform = TokenPlatform.grok

    func fetchQuota() async throws -> QuotaSnapshot {
        let now = Date()
        let object: [String: Any] = [
            "weekly": [
                "usedPercent": 28,
                "windowMinutes": 10_080,
                "resetsAt": now.addingTimeInterval(4.4 * 86_400).timeIntervalSinceReferenceDate,
            ],
            "updatedAt": now.timeIntervalSinceReferenceDate,
        ]
        return try JSONDecoder().decode(
            QuotaSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }
}

struct DemoAntigravityQuotaProvider: QuotaProviding {
    let platform = TokenPlatform.antigravity

    func fetchQuota() async throws -> QuotaSnapshot {
        let now = Date()
        let object: [String: Any] = [
            "session": [
                "usedPercent": 39,
                "windowMinutes": 300,
                "resetsAt": now.addingTimeInterval(3.2 * 3_600).timeIntervalSinceReferenceDate,
            ],
            "weekly": [
                "usedPercent": 17,
                "windowMinutes": 10_080,
                "resetsAt": now.addingTimeInterval(1.5 * 86_400).timeIntervalSinceReferenceDate,
            ],
            "updatedAt": now.timeIntervalSinceReferenceDate,
        ]
        return try JSONDecoder().decode(
            QuotaSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }
}

struct DemoWorkBuddyCreditCache: QuotaSnapshotCaching {
    func loadQuotas() async throws -> [TokenPlatform: QuotaSnapshot] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return [.workbuddy: QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil,
            updatedAt: calendar.startOfDay(for: Date()),
            accountCredits: WorkBuddyAccountCredits(remaining: 4_000, groups: [],
                accountScope: DemoWorkBuddyQuotaProvider.accountScope))]
    }
    func saveQuotas(_ snapshots: [TokenPlatform: QuotaSnapshot]) async throws {}
}

struct DemoWorkBuddyQuotaProvider: QuotaProviding {
    static let accountScope = UUID()
    let platform = TokenPlatform.workbuddy

    func fetchQuota() async throws -> QuotaSnapshot {
        if ProcessInfo.processInfo.environment["TOKENBAR_DEMO_WORKBUDDY_CREDITS"] == "unavailable" {
            throw NSError(domain: "TokenBar.DemoWorkBuddy", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "WorkBuddy 积分暂时无法读取。"])
        }
        let now = Date()
        if ProcessInfo.processInfo.environment["TOKENBAR_DEMO_WORKBUDDY_CREDITS"] == "hourglass" {
            let ledger = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_WORKBUDDY_LEDGER"] == "1"
                ? Self.ledger(asOf: now) : nil
            let credits = WorkBuddyAccountCredits(remaining: 3531.82, groups: [
                WorkBuddyCreditGroup(name: "平台奖励积分", remaining: 3031.82,
                    expiresAt: now.addingTimeInterval(2 * 86400), dateLabel: "最近到期"),
                WorkBuddyCreditGroup(name: "套餐基础积分", remaining: 500,
                    expiresAt: now.addingTimeInterval(20 * 86400), dateLabel: "下次刷新"),
                WorkBuddyCreditGroup(name: "model_exclusive", remaining: 0, expiresAt: nil),
            ], ledger: ledger, accountScope: Self.accountScope)
            return QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil,
                updatedAt: now, planType: "体验版", accountCredits: credits)
        }
        let object: [String: Any] = [
            "planType": "Pro",
            "accountCredits": [
                "remaining": 1_425.5,
                "groups": [
                    ["name": "套餐积分", "remaining": 1_225.5,
                     "expiresAt": now.addingTimeInterval(11 * 86_400).timeIntervalSinceReferenceDate],
                    ["name": "活动积分", "remaining": 200],
                ],
            ],
            "updatedAt": now.timeIntervalSinceReferenceDate,
        ]
        return try JSONDecoder().decode(
            QuotaSnapshot.self,
            from: JSONSerialization.data(withJSONObject: object))
    }

    private static func ledger(asOf: Date) -> WorkBuddyCreditLedger {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let today = calendar.startOfDay(for: asOf)
        let noonFiveDaysAgo = today.addingTimeInterval(-4.5 * 86_400)
        return WorkBuddyCreditLedger(asOf: asOf, coveredFrom: noonFiveDaysAgo, events: [
            WorkBuddyCreditEvent(at: noonFiveDaysAgo, charged: 88),
            WorkBuddyCreditEvent(at: today.addingTimeInterval(-3.5 * 86_400), charged: 345.2),
            WorkBuddyCreditEvent(at: today.addingTimeInterval(-1.5 * 86_400), charged: 38.74),
            WorkBuddyCreditEvent(at: today.addingTimeInterval(-0.5 * 86_400), charged: 179.56),
            WorkBuddyCreditEvent(at: asOf, charged: 268.45),
        ])
    }
}

struct DemoActivityProvider: ActivityProviding {
    func fetchActivity(
        sinceWeeklyResetAt: Date?,
        statisticsTimeZone _: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot
    {
        var resets: [TokenPlatform: Date] = [:]
        resets[.codex] = sinceWeeklyResetAt
        return try self.makeSnapshot(sinceWeeklyResetAtByPlatform: resets)
    }

    func fetchActivity(
        sinceWeeklyResetAtByPlatform: [TokenPlatform: Date],
        statisticsTimeZone _: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot
    {
        try self.makeSnapshot(sinceWeeklyResetAtByPlatform: sinceWeeklyResetAtByPlatform)
    }

    func fetchHistory(days: Int, endDate: String, statisticsTimeZone: TokenBarStatisticsTimeZone) async throws -> ActivitySnapshot {
        try self.makeSnapshot(sinceWeeklyResetAtByPlatform: [:], historyDays: days)
    }

    private func makeSnapshot(
        sinceWeeklyResetAtByPlatform: [TokenPlatform: Date], historyDays: Int = 30) throws -> ActivitySnapshot
    {
        let now = Date()
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let prompts = [
            "Refine the menu bar dashboard layout",
            "Implement session request aggregation",
            "Investigate weekly quota reset behavior",
            "Polish the activity chart colors",
            "Add clipboard summaries for requests",
            "Review token cache accounting",
            "Simplify the packaging script",
            "Improve empty state messaging",
            "Validate helper JSON decoding",
            "Tune the menu spacing and typography",
            "Add stable session ordering tests",
            "Document the TokenBar architecture",
        ]

        var sessions: [[String: Any]] = []
        var today = DemoTokenCounter()
        var todayByPlatform: [TokenPlatform: DemoTokenCounter] = [
            .codex: DemoTokenCounter(),
            .claude: DemoTokenCounter(),
            .grok: DemoTokenCounter(),
            .antigravity: DemoTokenCounter(),
        ]
        var requestCountByPlatform: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        var sessionCountByPlatform: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        var requestCount = 0
        for (sessionIndex, prompt) in prompts.enumerated() {
            let platform = sessionIndex.isMultiple(of: 2)
                ? TokenPlatform.codex
                : TokenPlatform.claude
            let model = platform == .codex
                ? (ProcessInfo.processInfo.environment["TOKENBAR_DEMO_MULTI_MODEL"] == "1" && !sessionIndex.isMultiple(of: 4) ? "gpt-5-mini" : "gpt-5")
                : "claude-sonnet-4-5"
            let provider = platform == .codex ? "openai" : "anthropic"
            let agent = platform == .codex ? "codex" : "claude"
            var requests: [[String: Any]] = []
            var sessionTokens = DemoTokenCounter()
            for requestIndex in 0 ..< 3 {
                let tokens = DemoTokenCounter(
                    input: Int64(1_400 + sessionIndex * 115 + requestIndex * 180),
                    output: Int64(720 + sessionIndex * 60 + requestIndex * 90),
                    cacheRead: Int64(2_800 + sessionIndex * 170 + requestIndex * 240),
                    cacheWrite: Int64(180 + requestIndex * 40),
                    reasoning: Int64(90 + requestIndex * 25))
                sessionTokens.add(tokens)
                today.add(tokens)
                todayByPlatform[platform]?.add(tokens)
                requestCount += 1
                requestCountByPlatform[platform, default: 0] += 1
                let startedAtMs = nowMs
                    - Int64(sessionIndex * 29 * 60 * 1000)
                    - Int64((2 - requestIndex) * 4 * 60 * 1000)
                let requestPrompt = requestIndex == 0
                    ? prompt
                    : ["Continue with the implementation", "Run focused validation"][requestIndex - 1]
                let serviceTier = sessionIndex.isMultiple(of: 3) ? "fast" : "standard"
                var request: [String: Any] = [
                    "id": "request-\(sessionIndex)-\(requestIndex)",
                    "platform": platform.rawValue,
                    "sessionId": "session-\(sessionIndex)",
                    "physicalSessionId": "physical-\(sessionIndex)",
                    "isSubagent": false,
                    "agent": agent,
                    "model": model,
                    "provider": provider,
                    "startedAtMs": startedAtMs,
                    "endedAtMs": startedAtMs + 82_000,
                    "durationMs": 82_000,
                    "modelDurationMs": 12_000,
                    "timeToFirstTokenMs": 4_800 + requestIndex * 650,
                    "tokens": tokens.object,
                    "costUsd": Double(tokens.total) / 1_000_000 * 4.2,
                    "costSource": "estimated",
                    "serviceTier": serviceTier,
                    "promptPreview": requestPrompt,
                    "outputPreview": "Completed the requested changes and verified the relevant behavior.",
                ]
                if requestIndex == 0, sessionIndex.isMultiple(of: 2) {
                    let mainTokens = tokens.scaled(numerator: 3, denominator: 4)
                    let childTokens = tokens.subtracting(mainTokens)
                    let childServiceTier = sessionIndex == 0 ? "standard" : serviceTier
                    if childServiceTier != serviceTier {
                        request["serviceTier"] = "mixed"
                    }
                    request["contributions"] = [
                        [
                            "id": "main-\(sessionIndex)-\(requestIndex)",
                            "platform": platform.rawValue,
                            "sessionId": "session-\(sessionIndex)",
                            "physicalSessionId": "physical-\(sessionIndex)",
                            "isSubagent": false,
                            "agent": agent,
                            "model": model,
                            "provider": provider,
                            "startedAtMs": startedAtMs,
                            "endedAtMs": startedAtMs + 48_000,
                            "durationMs": 48_000,
                            "modelDurationMs": 7_500,
                            "timeToFirstTokenMs": 4_800 + requestIndex * 650,
                            "tokens": mainTokens.object,
                            "costUsd": Double(mainTokens.total) / 1_000_000 * 4.2,
                            "costSource": "estimated",
                            "serviceTier": serviceTier,
                            "promptPreview": requestPrompt,
                            "outputPreview": "Coordinated the implementation and integrated the result.",
                        ],
                        [
                            "id": "child-\(sessionIndex)-\(requestIndex)",
                            "platform": platform.rawValue,
                            "sessionId": "session-\(sessionIndex)",
                            "physicalSessionId": "child-\(sessionIndex)",
                            "isSubagent": true,
                            "agent": "reviewer",
                            "model": model,
                            "provider": provider,
                            "startedAtMs": startedAtMs + 16_000,
                            "endedAtMs": startedAtMs + 82_000,
                            "durationMs": 66_000,
                            "modelDurationMs": 9_000,
                            "timeToFirstTokenMs": 6_200 + requestIndex * 700,
                            "tokens": childTokens.object,
                            "costUsd": Double(childTokens.total) / 1_000_000 * 4.2,
                            "costSource": "estimated",
                            "serviceTier": childServiceTier,
                            "promptPreview": "Review the implementation for edge cases.",
                            "outputPreview": "Verified the nested request grouping and copy ranges.",
                        ],
                    ]
                }
                requests.append(request)
            }

            sessionCountByPlatform[platform, default: 0] += 1
            sessions.append([
                "id": "session-\(sessionIndex)",
                "platform": platform.rawValue,
                "workspaceLabel": sessionIndex.isMultiple(of: 3) ? "TokenBar" : "Platform Adapter",
                "startedAtMs": nowMs - Int64((sessionIndex * 29 + 12) * 60 * 1000),
                "endedAtMs": nowMs - Int64(sessionIndex * 29 * 60 * 1000),
                "tokens": sessionTokens.object,
                "costUsd": Double(sessionTokens.total) / 1_000_000 * 4.2,
                "models": [model],
                "requests": Array(requests.reversed()),
            ])
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let calendar = Calendar(identifier: .gregorian)
        var days: [[String: Any]] = []
        var sourceDays: [TokenPlatform: [[String: Any]]] = [
            .codex: [], .claude: [], .grok: [], .antigravity: [],
        ]
        var range = DemoTokenCounter()
        var rangeByPlatform: [TokenPlatform: DemoTokenCounter] = [
            .codex: DemoTokenCounter(),
            .claude: DemoTokenCounter(),
            .grok: DemoTokenCounter(),
            .antigravity: DemoTokenCounter(),
        ]
        var rangeRequestCount = 0
        var rangeSessionCount = 0
        var rangeRequestCountByPlatform: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        var rangeSessionCountByPlatform: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        var weeklyByPlatform: [TokenPlatform: DemoTokenCounter] = [
            .codex: DemoTokenCounter(),
            .claude: DemoTokenCounter(),
            .grok: DemoTokenCounter(),
            .antigravity: DemoTokenCounter(),
        ]
        var weeklyRequestCount: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        var weeklySessionCount: [TokenPlatform: Int] = [
            .codex: 0, .claude: 0, .grok: 0, .antigravity: 0,
        ]
        for offset in (0 ..< historyDays).reversed() {
            let date = calendar.date(byAdding: .day, value: -offset, to: now) ?? now
            let wave = Int64((historyDays - 1 - offset) % 7)
            let tokens = DemoTokenCounter(
                input: 14_000 + wave * 1_800,
                output: 8_000 + wave * 900,
                cacheRead: 26_000 + wave * 3_200,
                cacheWrite: 1_200,
                reasoning: 2_200 + wave * 250)
            let primaryModel = tokens.scaled(numerator: 2, denominator: 3)
            let secondaryModel = tokens.subtracting(primaryModel)
            let dayCost = Double(tokens.total) / 1_000_000 * 4.2
            let dayAverageTPS = 24.5 + Double(wave) * 1.2
            let dayRequestCount = 12 + Int(wave)
            let daySessionCount = 4 + Int(wave % 3)
            let codexRequestCount = 8 + Int(wave / 2)
            let claudeRequestCount = 4 + Int(wave - wave / 2)
            let codexSessionCount = 3 + Int(wave % 2)
            let claudeSessionCount = 1 + Int(wave % 2)
            let codexCost = dayCost * Double(primaryModel.total) / Double(max(1, tokens.total))
            let claudeCost = dayCost * Double(secondaryModel.total) / Double(max(1, tokens.total))
            range.add(tokens)
            rangeRequestCount += dayRequestCount
            rangeSessionCount += daySessionCount
            for (
                platform,
                platformTokens,
                platformCost,
                platformRequestCount,
                platformSessionCount,
                model,
                provider
            ) in [
                (
                    TokenPlatform.codex,
                    primaryModel,
                    codexCost,
                    codexRequestCount,
                    codexSessionCount,
                    "gpt-5",
                    "openai"
                ),
                (
                    TokenPlatform.claude,
                    secondaryModel,
                    claudeCost,
                    claudeRequestCount,
                    claudeSessionCount,
                    "claude-sonnet-4-5",
                    "anthropic"
                ),
            ] {
                rangeByPlatform[platform]?.add(platformTokens)
                rangeRequestCountByPlatform[platform, default: 0] += platformRequestCount
                rangeSessionCountByPlatform[platform, default: 0] += platformSessionCount
                if let reset = sinceWeeklyResetAtByPlatform[platform], date >= reset {
                    weeklyByPlatform[platform]?.add(platformTokens)
                    weeklyRequestCount[platform, default: 0] += platformRequestCount
                    weeklySessionCount[platform, default: 0] += platformSessionCount
                }
                let modelParts: [(String, DemoTokenCounter)]
                if platform == .codex && ProcessInfo.processInfo.environment["TOKENBAR_DEMO_MANY_MODELS"] == "1" {
                    var remainder = platformTokens
                    var parts: [(String, DemoTokenCounter)] = []
                    for index in 1...14 {
                        let part = platformTokens.scaled(numerator: 1, denominator: 15)
                        parts.append(("fixture-model-\(index)", part))
                        remainder = remainder.subtracting(part)
                    }
                    parts.append(("fixture-model-15", remainder))
                    modelParts = parts
                } else if platform == .codex {
                    let sol = platformTokens.scaled(numerator: 4 + wave % 3, denominator: 10)
                    let terra = platformTokens.scaled(numerator: 2 + wave % 2, denominator: 10)
                    modelParts = [("gpt-6.1-sol", sol), ("gpt-6.1-terra", terra),
                                  ("gpt-6-astra", platformTokens.subtracting(sol).subtracting(terra))]
                } else {
                    modelParts = [(model, platformTokens)]
                }
                let modelRows: [[String: Any]] = modelParts.map { name, usage in
                    ["platform": platform.rawValue, "model": name, "provider": provider,
                     "tokens": usage.object,
                     "costUsd": platformCost * Double(usage.total) / Double(max(1, platformTokens.total)),
                     "requestCount": platformRequestCount, "sessionCount": platformSessionCount]
                }
                sourceDays[platform, default: []].append([
                    "date": formatter.string(from: date),
                    "tokens": platformTokens.object,
                    "costUsd": platformCost,
                    "averageGenerationTokensPerSecond": platform == .codex
                        ? dayAverageTPS + 3
                        : dayAverageTPS - 3,
                    "averageTimeToFirstTokenMs": platform == .codex ? 5_400 : 7_200,
                    "firstTokenSampleCount": platformRequestCount,
                    "requestCount": platformRequestCount,
                    "sessionCount": platformSessionCount,
                    "models": modelRows,
                ])
            }
            days.append([
                "date": formatter.string(from: date),
                "tokens": tokens.object,
                "costUsd": dayCost,
                "averageGenerationTokensPerSecond": dayAverageTPS,
                "averageTimeToFirstTokenMs": 6_300,
                "firstTokenSampleCount": dayRequestCount,
                "requestCount": dayRequestCount,
                "sessionCount": daySessionCount,
                "models": [
                    [
                        "platform": TokenPlatform.codex.rawValue,
                        "model": "gpt-5",
                        "provider": "openai",
                        "tokens": primaryModel.object,
                        "costUsd": codexCost,
                        "requestCount": codexRequestCount,
                        "sessionCount": codexSessionCount,
                    ],
                    [
                        "platform": TokenPlatform.claude.rawValue,
                        "model": "claude-sonnet-4-5",
                        "provider": "anthropic",
                        "tokens": secondaryModel.object,
                        "costUsd": claudeCost,
                        "requestCount": claudeRequestCount,
                        "sessionCount": claudeSessionCount,
                    ],
                ],
            ])
        }

        var sources: [[String: Any]] = []
        for platform in [TokenPlatform.codex, .claude, .grok, .antigravity] {
            let platformToday = todayByPlatform[platform] ?? DemoTokenCounter()
            let platformRange = rangeByPlatform[platform] ?? DemoTokenCounter()
            let averageTPS = switch platform {
            case .codex: 31.2
            case .claude: 23.4
            case .grok: 28.7
            case .antigravity: 26.5
            default: 0.0
            }
            var source: [String: Any] = [
                "platform": platform.rawValue,
                "today": [
                    "tokens": platformToday.object,
                    "costUsd": Double(platformToday.total) / 1_000_000 * 4.2,
                    "tokenCosts": platformToday.costObject,
                    "averageTimeToFirstTokenMs": 5_900,
                    "firstTokenSampleCount": requestCountByPlatform[platform] ?? 0,
                    "requestCount": requestCountByPlatform[platform] ?? 0,
                    "sessionCount": sessionCountByPlatform[platform] ?? 0,
                ],
                "rangeTotals": [
                    "tokens": platformRange.object,
                    "costUsd": Double(platformRange.total) / 1_000_000 * 4.2,
                    "tokenCosts": platformRange.costObject,
                    "averageGenerationTokensPerSecond": averageTPS,
                    "averageTimeToFirstTokenMs": 6_100,
                    "firstTokenSampleCount": rangeRequestCountByPlatform[platform] ?? 0,
                    "requestCount": rangeRequestCountByPlatform[platform] ?? 0,
                    "sessionCount": rangeSessionCountByPlatform[platform] ?? 0,
                ],
                "days": sourceDays[platform] ?? [],
            ]
            if let reset = sinceWeeklyResetAtByPlatform[platform] {
                let weekly = weeklyByPlatform[platform] ?? DemoTokenCounter()
                source["weeklySinceReset"] = [
                    "startedAtMs": Int64(reset.timeIntervalSince1970 * 1000),
                    "totals": [
                        "tokens": weekly.object,
                        "costUsd": Double(weekly.total) / 1_000_000 * 4.2,
                        "tokenCosts": weekly.costObject,
                        "averageGenerationTokensPerSecond": averageTPS,
                        "averageTimeToFirstTokenMs": 6_100,
                        "firstTokenSampleCount": weeklyRequestCount[platform] ?? 0,
                        "requestCount": weeklyRequestCount[platform] ?? 0,
                        "sessionCount": weeklySessionCount[platform] ?? 0,
                    ],
                ]
            }
            sources.append(source)
        }

        let demoEnvironment = ProcessInfo.processInfo.environment
        let memoryIncludesData = demoEnvironment["TOKENBAR_DEMO_MEMORY_EMPTY"] != "1"
            && demoEnvironment["TOKENBAR_DEMO_MEMORY_DISCONNECTED"] != "1"
            && demoEnvironment["TOKENBAR_DEMO_MEMORY_WAITING"] != "1"
        let memoryHasOtlpConnection = memoryIncludesData
            || demoEnvironment["TOKENBAR_DEMO_MEMORY_WAITING"] == "1"
        let object: [String: Any] = [
            "schemaVersion": 11,
            "generatedAtMs": nowMs,
            "timezone": TimeZone.current.identifier,
            "today": [
                "tokens": today.object,
                "costUsd": Double(today.total) / 1_000_000 * 4.2,
                "tokenCosts": today.costObject,
                "averageTimeToFirstTokenMs": 5_900,
                "firstTokenSampleCount": requestCount,
                "requestCount": requestCount,
                "sessionCount": sessions.count,
            ],
            "rangeTotals": [
                "tokens": range.object,
                "costUsd": Double(range.total) / 1_000_000 * 4.2,
                "tokenCosts": range.costObject,
                "averageGenerationTokensPerSecond": 27.3,
                "averageTimeToFirstTokenMs": 6_300,
                "firstTokenSampleCount": rangeRequestCount,
                "requestCount": rangeRequestCount,
                "sessionCount": rangeSessionCount,
            ],
            "sessions": sessions,
            "days": days,
            "sources": sources,
            "memoryUsage": self.makeMemoryUsage(
                now: now,
                formatter: formatter,
                calendar: calendar,
                includesData: memoryIncludesData,
                hasOtlpConnection: memoryHasOtlpConnection),
        ]
        // This path transforms only the synthetic object above. It never opens
        // a provider database, transcript, cache, or pricing file.
        let previewScope = demoEnvironment["TOKENBAR_DEMO_SCOPE"].flatMap(DashboardScope.init(rawValue:))
        let previewObject = switch previewScope {
        case .zcode: self.platformPreviewObject(object, platform: .zcode)
        case .workbuddy: self.platformPreviewObject(object, platform: .workbuddy)
        default: object
        }
        return try JSONDecoder().decode(ActivitySnapshot.self, from: JSONSerialization.data(withJSONObject: previewObject))
    }

    private func platformPreviewObject(_ object: [String: Any], platform: TokenPlatform) -> [String: Any] {
        func transform(_ value: Any) -> Any {
            if let values = value as? [Any] { return values.map(transform) }
            if let dictionary = value as? [String: Any] {
                var mapped = dictionary.mapValues(transform)
                if dictionary["platform"] as? String == "codex" {
                    mapped["platform"] = platform.rawValue
                    if platform == .zcode, let duration = dictionary["modelDurationMs"] as? Int,
                       let firstToken = dictionary["timeToFirstTokenMs"] as? Int {
                        mapped["modelDurationMs"] = duration + firstToken
                    }
                }
                // Fixture models deliberately have no asserted billing rate.
                if mapped["costUsd"] != nil { mapped["costUsd"] = 0 }
                if mapped["costSource"] != nil { mapped["costSource"] = "unknown" }
                mapped.removeValue(forKey: "tokenCosts")
                return mapped
            }
            if let text = value as? String {
                switch text {
                case "gpt-5": return "gpt-6.1-sol"
                case "gpt-5-mini": return "gemini-3.8-flash"
                default: return text
                }
            }
            return value
        }
        return transform(object) as? [String: Any] ?? object
    }

    private func makeMemoryUsage(
        now: Date,
        formatter: DateFormatter,
        calendar: Calendar,
        includesData: Bool,
        hasOtlpConnection: Bool) -> [String: Any]
    {
        var phase1Range = DemoMemoryCounter()
        var phase2Range = DemoMemoryCounter()
        var memoryDays: [[String: Any]] = []
        for offset in (0 ..< 30).reversed() {
            let date = calendar.date(byAdding: .day, value: -offset, to: now) ?? now
            let index = 29 - offset
            let hasMemoryRun = includesData && ![3, 8, 14, 21, 26].contains(index)
            let wave = Int64(index % 6)
            let phase1 = hasMemoryRun
                ? DemoMemoryCounter(
                    total: 104_000 + wave * 9_200,
                    input: 91_000 + wave * 8_000,
                    cachedInput: 62_000 + wave * 5_600,
                    cacheWriteInput: 3_200 + wave * 300,
                    output: 13_000 + wave * 1_200,
                    reasoningOutput: 3_900 + wave * 420)
                : DemoMemoryCounter()
            let phase2 = hasMemoryRun
                ? DemoMemoryCounter(
                    total: 47_000 + wave * 4_100,
                    input: 39_000 + wave * 3_500,
                    cachedInput: 26_000 + wave * 2_500,
                    cacheWriteInput: 1_100 + wave * 100,
                    output: 8_000 + wave * 600,
                    reasoningOutput: 2_300 + wave * 220)
                : DemoMemoryCounter()
            phase1Range.add(phase1)
            phase2Range.add(phase2)
            memoryDays.append([
                "date": formatter.string(from: date),
                "phase1": phase1.object,
                "phase2": phase2.object,
            ])
        }
        let today = memoryDays.last ?? [
            "phase1": DemoMemoryCounter().object,
            "phase2": DemoMemoryCounter().object,
        ]
        return [
            "collectedFromMs": Int64(
                (calendar.date(byAdding: .day, value: -29, to: now) ?? now)
                    .timeIntervalSince1970 * 1000),
            "lastReceivedAtMs": hasOtlpConnection
                ? Int64(now.addingTimeInterval(-6 * 60).timeIntervalSince1970 * 1000)
                : NSNull(),
            "lastMemoryReceivedAtMs": includesData
                ? Int64(now.addingTimeInterval(-6 * 60).timeIntervalSince1970 * 1000)
                : NSNull(),
            "observationCount": includesData ? 300 : 0,
            "today": [
                "phase1": today["phase1"] ?? DemoMemoryCounter().object,
                "phase2": today["phase2"] ?? DemoMemoryCounter().object,
            ],
            "rangeTotals": [
                "phase1": phase1Range.object,
                "phase2": phase2Range.object,
            ],
            "days": memoryDays,
        ]
    }
}

struct DemoRequestDetailProvider: RequestDetailProviding {
    func fetchDetail(for request: RequestSummary) async throws -> RequestDetail {
        RequestDetail(
            prompt: """
            \(request.promptPreview ?? "Refine the TokenBar experience")

            Keep the menu compact, preserve Tokscale-compatible accounting, and make the hierarchy easy to scan.
            """,
            output: """
            Implemented the requested TokenBar update.

            - Preserved the full multiline response.
            - Added focused offline validation.
            - Kept request content in memory only.

            The request detail view can scroll when the transcript is longer than the menu.
            """)
    }
}

private struct DemoTokenCounter {
    var input: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0
    var reasoning: Int64 = 0

    var total: Int64 {
        self.input + self.output + self.cacheRead + self.cacheWrite + self.reasoning
    }

    var object: [String: Int64] {
        [
            "input": self.input,
            "output": self.output,
            "cacheRead": self.cacheRead,
            "cacheWrite": self.cacheWrite,
            "reasoning": self.reasoning,
        ]
    }

    var costObject: [String: Double] {
        let rate = 4.2 / 1_000_000
        return [
            "input": Double(self.input) * rate,
            "output": Double(self.output) * rate,
            "cacheRead": Double(self.cacheRead) * rate,
            "cacheWrite": Double(self.cacheWrite) * rate,
            "reasoning": Double(self.reasoning) * rate,
        ]
    }

    mutating func add(_ other: DemoTokenCounter) {
        self.input += other.input
        self.output += other.output
        self.cacheRead += other.cacheRead
        self.cacheWrite += other.cacheWrite
        self.reasoning += other.reasoning
    }

    func scaled(numerator: Int64, denominator: Int64) -> DemoTokenCounter {
        DemoTokenCounter(
            input: self.input * numerator / denominator,
            output: self.output * numerator / denominator,
            cacheRead: self.cacheRead * numerator / denominator,
            cacheWrite: self.cacheWrite * numerator / denominator,
            reasoning: self.reasoning * numerator / denominator)
    }

    func subtracting(_ other: DemoTokenCounter) -> DemoTokenCounter {
        DemoTokenCounter(
            input: self.input - other.input,
            output: self.output - other.output,
            cacheRead: self.cacheRead - other.cacheRead,
            cacheWrite: self.cacheWrite - other.cacheWrite,
            reasoning: self.reasoning - other.reasoning)
    }
}

private struct DemoMemoryCounter {
    var total: Int64 = 0
    var input: Int64 = 0
    var cachedInput: Int64 = 0
    var cacheWriteInput: Int64 = 0
    var output: Int64 = 0
    var reasoningOutput: Int64 = 0

    var object: [String: Int64] {
        [
            "total": self.total,
            "input": self.input,
            "cachedInput": self.cachedInput,
            "cacheWriteInput": self.cacheWriteInput,
            "output": self.output,
            "reasoningOutput": self.reasoningOutput,
        ]
    }

    mutating func add(_ other: DemoMemoryCounter) {
        self.total += other.total
        self.input += other.input
        self.cachedInput += other.cachedInput
        self.cacheWriteInput += other.cacheWriteInput
        self.output += other.output
        self.reasoningOutput += other.reasoningOutput
    }
}

@MainActor
enum DemoPreviewRenderer {
    private static var isDark: Bool {
        ProcessInfo.processInfo.environment["TOKENBAR_DEMO_COLOR_SCHEME"] == "dark"
    }

    static func render(model: DashboardModel, path: String, skinID: TokenBarSkinID? = nil) throws {
        if let rawScope = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SCOPE"],
           let scope = DashboardScope(rawValue: rawScope)
        {
            model.scope = scope
        }
        let showsClaude = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SHOWS_CLAUDE"] != "0"
        let showsGrok = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SHOWS_GROK"] != "0"
        let showsAntigravity = ProcessInfo.processInfo
            .environment["TOKENBAR_DEMO_SHOWS_ANTIGRAVITY"] != "0"
        let showsZCode = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SHOWS_ZCODE"] == "1"
            || (ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SCOPE"] == "zcode"
                && ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SHOWS_ZCODE"] != "0")
        let showsWorkBuddy = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SCOPE"] == "workbuddy"
            || ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SHOWS_WORKBUDDY"] == "1"
        let visibleScopes = DashboardScope.visibleScopes(
            showsClaude: showsClaude,
            showsGrok: showsGrok,
            showsAntigravity: showsAntigravity,
            showsZCode: showsZCode,
            showsWorkBuddy: showsWorkBuddy)
        if !visibleScopes.contains(model.scope) {
            model.scope = .codex
        }
        let sections = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_DASHBOARD_SECTIONS"]
            .map { value in
                value.split(separator: ",")
                    .compactMap { TokenBarDashboardSection(rawValue: String($0)) }
            } ?? DashboardSummaryView.defaultSections
        let quotaPresentation = QuotaMenuPresentation()
        quotaPresentation.workBuddyDetailsExpanded = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_CREDIT_DETAILS"] == "1"
        let height = DashboardSummaryView.preferredHeight(
            quota: model.quotaState(for: model.scope.platform).value,
            providesQuota: model.providesQuota(for: model.scope.platform),
            platform: model.scope.platform,
            showsClaude: showsClaude,
            showsGrok: showsGrok,
            showsAntigravity: showsAntigravity,
            showsZCode: showsZCode,
            showsWorkBuddy: showsWorkBuddy,
            sections: sections, workBuddyDetailsExpanded: quotaPresentation.workBuddyDetailsExpanded)
        let skin = TokenBarSkinStyle(id: skinID ?? TokenBarSettings.shared.appearance.skin,
                                     systemDark: self.isDark, preferences: TokenBarSettings.shared.appearance,
                                     classicAccent: .purple)
        let content = DashboardSummaryView(
            model: model,
            showsClaude: showsClaude,
            showsGrok: showsGrok,
            showsAntigravity: showsAntigravity,
            showsZCode: showsZCode,
            showsWorkBuddy: showsWorkBuddy,
            usesWeekdayWeeklyPacing: false,
            accentColor: .purple,
            sections: sections,
            onConnectWorkBuddy: {}, quotaPresentation: quotaPresentation)
            .frame(width: 384, height: height, alignment: .top)
            .background(skin.isClassic ? (self.isDark ? Color(nsColor: .darkGray) : Color.white) : skin.background)
            .tokenBarSkin(skin)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 384, height: height)
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        host.frame = canvas.bounds
        canvas.addSubview(host)
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered,
            defer: false, screen: NSScreen.main)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { window.close() }
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderRows(model: DashboardModel, path: String) throws {
        guard
            let session = model.activitySnapshot?.sessions.first,
            let request = session.requests.first(where: { $0.physicalRequests.count > 1 })
                ?? session.requests.first
        else {
            return
        }

        let width: CGFloat = 384
        let physicalRequests = Array(request.physicalRequests.prefix(3))
        let rowCount = 2 + physicalRequests.count
        let canvas = DemoRowPreviewCanvas(
            frame: NSRect(
                x: 0,
                y: 0,
                width: width,
                height: TokenMenuRowView.rowHeight * CGFloat(rowCount - 1) + TokenMenuRowView.compactRowHeight))
        let sessionRow = TokenMenuRowView(width: width, compact: true)
        sessionRow.configure(
            title: session.menuDisplayTitle,
            cost: session.menuCostText,
            detail: session.tokens.total.compactCount,
            trailing: Date(timeIntervalSince1970: Double(session.endedAtMs) / 1000).demoClockText,
            showsChevron: true,
            badge: session.menuServiceTierBadge,
            rate: nil)

        let requestRow = TokenMenuRowView(width: width)
        requestRow.configure(
            title: request.menuRowTitle,
            cost: request.menuCostText,
            detail: [request.tokens.requestMenuDetail, request.menuTTFTText]
                .compactMap { $0 }.joined(separator: " · "),
            trailing: "\(request.startedAt.demoClockText) · \(request.menuDurationText)",
            showsChevron: true,
            badge: request.menuServiceTierBadge,
            rate: request.menuAverageTPSText)

        var rows = [sessionRow, requestRow]
        rows.append(contentsOf: physicalRequests.map { physicalRequest in
            let row = TokenMenuRowView(width: width)
            row.configure(
                title: physicalRequest.agentRequestMenuTitle,
                cost: physicalRequest.menuCostText,
                detail: [physicalRequest.tokens.requestMenuDetail, physicalRequest.menuTTFTText]
                    .compactMap { $0 }.joined(separator: " · "),
                trailing: "\(physicalRequest.startedAt.demoClockText) · \(physicalRequest.menuDurationText)",
                showsChevron: true,
                badge: physicalRequest.menuServiceTierBadge,
                rate: physicalRequest.menuAverageTPSText)
            return row
        })
        var rowY = canvas.bounds.height
        for row in rows {
            row.applySkin(.init(settings: .shared, systemDark: self.isDark))
            rowY -= row.frame.height
            row.frame.origin.y = rowY
            canvas.addSubview(row)
        }
        canvas.layoutSubtreeIfNeeded()

        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(canvas.bounds.width * 2),
            pixelsHigh: Int(canvas.bounds.height * 2),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else {
            return
        }
        representation.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else { return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    static func renderActivityDetail(model: DashboardModel, path: String) throws {
        let content = ActivityDetailView(
            model: model,
            usesWeekdayWeeklyPacing: false,
            accentColor: .purple)
            .frame(
                width: ActivityDetailView.preferredWidth,
                height: ActivityDetailView.preferredHeight)
            .background(Color.white)
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(
            x: 0,
            y: 0,
            width: ActivityDetailView.preferredWidth,
            height: ActivityDetailView.preferredHeight)
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        host.frame = canvas.bounds
        canvas.addSubview(host)
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderMemory(model: DashboardModel, path: String) throws {
        let previewDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenBarMemoryPreview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: previewDirectory) }
        let isEmpty = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_MEMORY_EMPTY"] == "1"
        let configurationService = CodexMemoryConfigurationService(
            configurationURL: previewDirectory.appendingPathComponent("config.toml"))
        if !isEmpty {
            try configurationService.install()
        }
        let telemetry = MemoryTelemetryController(
            paths: MemoryTelemetryPaths(directoryURL: previewDirectory),
            configurationService: configurationService,
            environment: [:],
            initialReceiverState: .listening(
                startedAt: Date().addingTimeInterval(-29 * 86_400)),
            initialConfigurationState: isEmpty ? .notConfigured : .configured)
        let usage = model.activitySnapshot?.memoryUsage
        let content = HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Menu summary")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                MemorySummarySection(
                    usage: usage,
                    receiverState: telemetry.receiverState,
                    configurationState: telemetry.configurationState,
                    accentColor: .purple)
                    .frame(
                        width: 384,
                        height: MemorySummarySection.preferredHeight,
                        alignment: .top)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Detail submenu")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                MemoryDetailView(
                    model: model,
                    telemetry: telemetry,
                    accentColor: .purple)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(20)
        .frame(width: 984, height: 582, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 984, height: 582)
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        host.frame = canvas.bounds
        canvas.addSubview(host)
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderRequestDetail(path: String) throws {
        let view = RequestDetailMenuView()
        view.applySkin(.init(settings: .shared, systemDark: self.isDark))
        view.show(
            prompt: """
            Build a compact menu bar dashboard.

            Preserve multiline prompts and code such as:
            let refreshInterval = Duration.seconds(300)
            """,
            output: (0 ..< 14)
                .map { "Result line \($0 + 1): request details remain readable and scrollable." }
                .joined(separator: "\n"))
        let canvas = DemoRowPreviewCanvas(frame: view.bounds)
        view.frame = canvas.bounds
        canvas.addSubview(view)
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderSettings(path: String, page: SettingsPage = .general, size: CGSize = .init(width: 860, height: 650)) throws {
        let activitySync = ActivitySyncController(
            settings: .shared,
            credentials: DemoActivitySyncCredentialStore())
        let loginItem = LoginItemController(service: DemoLoginItemService())
        let content = TokenBarSettingsView(
            settings: .shared,
            loginItem: loginItem,
            activitySync: activitySync,
            initialPage: page)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, self.isDark ? .dark : .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: size)
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        host.frame = canvas.bounds
        canvas.addSubview(host)
        let window = NSWindow(contentRect: canvas.bounds, styleMask: .borderless, backing: .buffered,
                              defer: false, screen: NSScreen.main)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: self.isDark ? .darkAqua : .aqua)
        window.contentView = canvas
        defer { window.close() }
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderPricing(path: String) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenBarPricingPreview-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ModelPricingStore(fileURL: directory.appendingPathComponent("prices.json"))
        try store.upsert(ModelPriceOverride(
            platform: .codex, modelID: "example-model", serviceTier: .standard,
            inputPerMillion: 2, cachedInputPerMillion: 0.2,
            cacheWritePerMillion: 0, outputPerMillion: 10))
        let content = ModelPricingSettingsView(
            store: store,
            quoteService: ModelPriceQuoteService(),
            observedModels: [.init(platform: .codex, modelID: "example-model")])
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 620, height: 660)
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        canvas.addSubview(host)
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderResetCredits(snapshot: QuotaResetCreditsSnapshot, sampledAt: Date, path: String) throws {
        let content = ResetCreditsDetailView(snapshot: snapshot, sampledAt: sampledAt)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(
            x: 0, y: 0, width: ResetCreditsDetailView.preferredWidth,
            height: ResetCreditsDetailView.preferredHeight(for: snapshot))
        let canvas = DemoRowPreviewCanvas(frame: host.bounds)
        canvas.addSubview(host)
        try self.render(view: canvas, scale: 2, path: path)
    }

    static func renderStatus(path: String) throws {
        let state = ProcessInfo.processInfo.environment["TOKENBAR_DEMO_STATUS_TONE"]
        let tone: StatusSpeedTone = state == "slow" ? .slow : state == "active" ? .active : .idle
        let rate = state == "idle" ? "0t/s" : state == "slow" ? "12.5t/s" : "58.3t/s"
        let statusImage = StatusLabelRenderer.layout(
            contents: [StatusBarPlatformContent(
                scope: .codex,
                top: state == nil ? "132M" : rate,
                bottom: state == nil ? "61%" : "417M",
                unreadCount: 2,
                trendRates: [42, 48, 38, 61, 65, 57, 81, 69, 75, 52, 68, 72, 64, 77, 83, 70],
                speedTone: tone,
                topIsSpeed: state != nil)]).image
        let padding: CGFloat = 4
        let canvas = DemoRowPreviewCanvas(frame: NSRect(
            x: 0,
            y: 0,
            width: statusImage.size.width + padding * 2,
            height: statusImage.size.height + padding * 2))
        let imageView = NSImageView(frame: NSRect(
            x: padding,
            y: padding,
            width: statusImage.size.width,
            height: statusImage.size.height))
        imageView.image = statusImage
        imageView.imageScaling = .scaleNone
        imageView.contentTintColor = statusImage.isTemplate ? .labelColor : nil
        canvas.addSubview(imageView)
        canvas.layoutSubtreeIfNeeded()

        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(canvas.bounds.width * 8),
            pixelsHigh: Int(canvas.bounds.height * 8),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else {
            return
        }
        representation.size = canvas.bounds.size
        canvas.cacheDisplay(in: canvas.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else { return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private static func render(view: NSView, scale: CGFloat, path: String) throws {
        view.layoutSubtreeIfNeeded()
        guard let representation = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale),
            pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0)
        else {
            return
        }
        representation.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else { return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

private final class DemoRowPreviewCanvas: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        self.bounds.fill()
    }
}

struct DemoActivitySyncCredentialStore: ActivitySyncCredentialStoring {
    func loadToken() throws -> String? { "demo-token" }
    func saveToken(_: String?) throws {}
}

private extension Date {
    var demoClockText: String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }
}

@MainActor
private final class DemoLoginItemService: LoginItemServicing {
    var status = LoginItemServiceStatus.notRegistered

    func register() {
        self.status = .enabled
    }

    func unregister() {
        self.status = .notRegistered
    }

    func openSystemSettings() {}
}
#endif

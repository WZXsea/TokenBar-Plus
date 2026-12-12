import Foundation

public struct WorkBuddyCreditGroup: Codable, Equatable, Sendable {
    public let name: String
    public let remaining: Double
    public let expiresAt: Date?
    public let dateLabel: String?

    public init(name: String, remaining: Double, expiresAt: Date?, dateLabel: String? = nil) {
        self.name = name
        self.remaining = remaining
        self.expiresAt = expiresAt
        self.dateLabel = dateLabel
    }
}

public struct WorkBuddyAccountCredits: Codable, Equatable, Sendable {
    public let remaining: Double
    public let groups: [WorkBuddyCreditGroup]
    public internal(set) var ledger: WorkBuddyCreditLedger?
    let accountScope: UUID?

    public init(
        remaining: Double, groups: [WorkBuddyCreditGroup], ledger: WorkBuddyCreditLedger? = nil, accountScope: UUID? = nil)
    {
        self.remaining = remaining
        self.groups = groups
        self.ledger = ledger
        self.accountScope = accountScope
    }
}

public enum WorkBuddyQuotaServiceError: LocalizedError, Sendable {
    case authorizationRequired
    case authorizationInProgress
    case requestUnavailable
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .authorizationRequired:
            "请连接 WorkBuddy 官网并登录账号。"
        case .authorizationInProgress:
            "请在 WorkBuddy 官网完成登录，再关闭连接窗口。"
        case .requestUnavailable:
            "暂时无法刷新 WorkBuddy 账户积分，请稍后重试。"
        case .invalidResponse:
            "WorkBuddy 官网未返回可辨识的账户积分。"
        }
    }
}

protocol WorkBuddyCreditLedgerProviding: QuotaProviding {
    func currentAccountScope() async -> UUID?
    func fetchCreditLedger(asOf: Date, expectedAccountScope: UUID) async throws -> WorkBuddyCreditLedger
}

public struct WorkBuddyQuotaService: QuotaProviding, Sendable {
    public let platform = TokenPlatform.workbuddy

    public init() {}

    public func fetchQuota() async throws -> QuotaSnapshot {
        try await WorkBuddyAccountConnection.shared.fetchQuota()
    }
}

extension WorkBuddyQuotaService: WorkBuddyCreditLedgerProviding {
    func currentAccountScope() async -> UUID? {
        await WorkBuddyAccountConnection.shared.currentAccountScope
    }

    func fetchCreditLedger(asOf: Date, expectedAccountScope: UUID) async throws -> WorkBuddyCreditLedger {
        try await WorkBuddyAccountConnection.shared.fetchCreditLedger(asOf: asOf, expectedAccountScope: expectedAccountScope)
    }
}

struct WorkBuddyPortalSummary: Decodable {
    struct Group: Decodable {
        let kind: String
        let remaining: Double
    }

    struct DisplayGroup: Decodable {
        let name: String
        let date: String?
        let remaining: Double?
    }

    let remaining: Double?
    let groups: [Group]
    let plan: String?
    let displayedRemaining: Double?
    let displayedGroups: [DisplayGroup]
    let displayedPlan: String?

    private static let groupNames = [
        "plan_base": "套餐基础积分",
        "plan_bonus": "套餐赠送积分",
        "model_exclusive": "模型专属积分",
        "addon": "购买积分",
        "benefit": "平台奖励积分",
    ]

    func snapshot(at timestamp: Date, accountScope: UUID? = nil) throws -> QuotaSnapshot {
        guard let total = self.remaining ?? self.displayedRemaining, total.isFinite, total >= 0 else {
            throw WorkBuddyQuotaServiceError.invalidResponse
        }

        var balances: [String: Double] = [:]
        for group in self.groups where group.remaining.isFinite && group.remaining >= 0 {
            let name = Self.groupNames[group.kind] ?? group.kind
            balances[name, default: 0] += group.remaining
        }
        let displayNames = self.displayedGroups.map(\.name)
        let names = displayNames + balances.keys.filter { !displayNames.contains($0) }.sorted()
        var seen = Set<String>()
        let groups: [WorkBuddyCreditGroup] = names.compactMap { name in
            guard seen.insert(name).inserted else { return nil }
            let display = self.displayedGroups.first { $0.name == name }
            guard let remaining = balances[name] ?? display?.remaining, remaining.isFinite, remaining >= 0 else {
                return nil
            }
            let date = display?.date.flatMap(Self.portalDate)
            let dateLabel = date.flatMap { _ in display?.date.flatMap(Self.portalDateLabel) }
            return WorkBuddyCreditGroup(
                name: name,
                remaining: remaining,
                expiresAt: date,
                dateLabel: dateLabel)
        }

        return QuotaSnapshot(
            session: nil, weekly: nil, resetCredits: nil,
            updatedAt: timestamp, origin: .liveProvider,
            planType: self.displayedPlan ?? self.plan,
            accountCredits: WorkBuddyAccountCredits(remaining: total, groups: groups, accountScope: accountScope))
    }

    private static func portalDate(_ text: String) -> Date? {
        guard let range = text.range(of: #"[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}"#,
                                     options: .regularExpression) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai")
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return formatter.date(from: String(text[range]))
    }

    private static func portalDateLabel(_ text: String) -> String? {
        if text.hasPrefix("下次刷新时间") { return "下次刷新" }
        if text.hasPrefix("最近到期时间") { return "最近到期" }
        if text.hasPrefix("到期时间") { return "到期" }
        return nil
    }
}

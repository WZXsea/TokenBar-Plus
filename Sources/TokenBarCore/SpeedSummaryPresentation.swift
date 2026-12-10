import Foundation

/// Latest role-scoped observation plus a separately labelled all-agent daily rate.
public struct SpeedSummaryPresentation: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        public let turnID: String
        public let endedAtMs: Int64
        public let tokensPerSecond: Double
        public let timeToFirstTokenMs: Int64?

        public var endedAt: Date {
            Date(timeIntervalSince1970: Double(self.endedAtMs) / 1_000)
        }
    }

    public let latestSample: Sample?
    public let todayTokensPerSecond: Double?

    public init(snapshot: ActivitySnapshot?, platform: TokenPlatform, scope: SpeedAgentScope = .main) {
        guard let snapshot else {
            self.latestSample = nil
            self.todayTokensPerSecond = nil
            return
        }

        self.latestSample = RecordedSpeedSamples.newestFirst(
            snapshot: snapshot, platform: platform, scope: scope).first?.summarySample

        // Source totals cover all of today's observations, including sessions
        // outside the recent-session list. Never substitute an all-time rate.
        let totals: ActivityTotals?
        if let source = snapshot.sourceSnapshots.first(where: { $0.platform == platform }) {
            totals = source.today
        } else if platform == .codex,
                  snapshot.sourceSnapshots.isEmpty,
                  snapshot.sessions.allSatisfy({ $0.platformID == .codex })
        {
            totals = snapshot.today
        } else {
            totals = nil
        }
        self.todayTokensPerSecond = Self.validRate(totals?.averageGenerationTokensPerSecond)
    }

    init(latestSample: Sample?, todayTokensPerSecond: Double?) {
        self.latestSample = latestSample
        self.todayTokensPerSecond = todayTokensPerSecond
    }

    public static func title(for platform: TokenPlatform) -> String {
        platform == .zcode ? "响应速率" : "生成速度"
    }

    public static func helpText(for platform: TokenPlatform) -> String {
        if platform == .workbuddy {
            return "按模型调用统计。生成速率为输出 token（含推理）除以扣除首 token 等待后的生成时长。"
        }
        return platform == .zcode
            ? "默认展示主智能体，子智能体可切换查看。输出与推理 Token ÷ 模型请求总耗时，含首 Token 等待；工具耗时另计。今日全体均速含主、子智能体。"
            : "默认展示主智能体最近一轮的模型样本，子智能体可切换查看；同轮调用可能已合并。速率为输出与推理 Token ÷ 来源记录的模型耗时。Codex 有生成起点时将首 Token 等待另计；工具耗时独立。今日全体均速含主、子智能体，按耗时加权。"
    }

    public var latestSpeedValueText: String {
        Self.rateValueText(self.latestSample?.tokensPerSecond)
    }

    public var todaySpeedText: String {
        self.todayTokensPerSecond.map { "\(Self.rateValueText($0)) tok/s" } ?? "—"
    }

    public var latestFirstTokenText: String {
        guard let milliseconds = self.latestSample?.timeToFirstTokenMs else { return "—" }
        if milliseconds < 1_000 {
            return "\(milliseconds) ms"
        }
        return String(
            format: "%.1f s",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(milliseconds) / 1_000)
    }

    private static func validRate(_ rate: Double?) -> Double? {
        guard let rate, rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    public static func rateValueText(_ rate: Double?) -> String {
        guard let rate = Self.validRate(rate) else { return "—" }
        let value: Double
        let format: String
        switch rate {
        case 1_000_000...:
            value = rate / 1_000_000
            format = "%.1fM"
        case 1_000...:
            value = rate / 1_000
            format = "%.1fK"
        case 100...:
            value = rate
            format = "%.0f"
        case 10...:
            value = rate
            format = "%.1f"
        case 0.01...:
            value = rate
            format = "%.2f"
        default:
            return "<0.01"
        }
        return String(format: format, locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

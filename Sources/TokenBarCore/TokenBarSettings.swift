import Foundation
import Observation

public enum TokenBarTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case system
    case blue
    case purple
    case green
    case orange
    case pink

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .system: "跟随系统"
        case .blue: "蓝色"
        case .purple: "紫色"
        case .green: "绿色"
        case .orange: "橙色"
        case .pink: "粉色"
        }
    }
}

public enum TokenBarRecentSessionCount: Int, CaseIterable, Codable, Identifiable, Sendable {
    case three = 3
    case five = 5
    case ten = 10

    public var id: Self { self }
}

public enum TokenBarRefreshInterval: Int, CaseIterable, Codable, Identifiable, Sendable {
    // Negative raw values encode seconds; legacy positive values retain minutes.
    case oneSecond = -1
    case twoSeconds = -2
    case fiveSeconds = -5
    case tenSeconds = -10
    case thirtySeconds = -30

    // Keep these persisted minute values compatible with existing installations.
    case oneMinute = 1
    case fiveMinutes = 5
    case tenMinutes = 10
    case fifteenMinutes = 15

    public var id: Self { self }
    public var duration: Duration {
        .seconds(self.rawValue < 0 ? -self.rawValue : self.rawValue * 60)
    }

    public var displayName: String {
        self.rawValue < 0 ? "\(-self.rawValue) 秒" : "\(self.rawValue) 分钟"
    }
}

public enum TokenBarResetCelebration: String, CaseIterable, Codable, Identifiable, Sendable {
    case off
    case session
    case weekly
    case both

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .off: "关闭"
        case .session: "5 小时额度重置"
        case .weekly: "每周额度重置"
        case .both: "5 小时及每周额度重置"
        }
    }

    public func includes(_ window: QuotaResetWindow) -> Bool {
        switch (self, window) {
        case (.session, .session), (.weekly, .weekly), (.both, _):
            true
        default:
            false
        }
    }
}

public enum TokenBarStatisticsTimeZone: String, CaseIterable, Codable, Identifiable, Sendable {
    case utc
    case local

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .utc: "UTC（与 Codex 一致）"
        case .local: "本地时间"
        }
    }

    var processEnvironmentValue: String {
        switch self {
        case .utc: "UTC"
        case .local: TimeZone.autoupdatingCurrent.identifier
        }
    }
}

public enum QuotaGaugePointer: String, CaseIterable, Codable, Identifiable, Sendable {
    case swallow
    case nib

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .swallow: "折纸燕"
        case .nib: "双色钢笔尖"
        }
    }
}

public enum QuotaGaugeMount: String, CaseIterable, Codable, Identifiable, Sendable {
    case orbit
    case center

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .orbit: "外轨贴标"
        case .center: "圆心指针"
        }
    }
}

public enum QuotaGaugeOutline: String, CaseIterable, Codable, Identifiable, Sendable {
    case bold
    case fine

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .bold: "粗描边"
        case .fine: "细线稿"
        }
    }
}

public enum TokenBarDashboardSection: String, CaseIterable, Codable, Identifiable, Sendable {
    case speed
    case quota
    case today
    case weeklyReset
    case activity
    case memory
    case recentSessions

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .speed: "Token 速率"
        case .quota: "额度"
        case .today: "今日用量"
        case .weeklyReset: "每周重置以来"
        case .activity: "使用记录"
        case .memory: "Codex 记忆"
        case .recentSessions: "最近会话"
        }
    }
}

public enum TokenBarStatusMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case todayTokens
    case latestSpeed
    case todayAverageSpeed
    case weeklyRemaining
    case sessionRemaining
    case todayCost
    case timeToFirstToken
    case none

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .todayTokens: "今日 Token 数"
        case .latestSpeed: "最近生成速率"
        case .todayAverageSpeed: "今日平均速率"
        case .weeklyRemaining: "每周剩余额度"
        case .sessionRemaining: "5 小时剩余额度"
        case .todayCost: "今日费用"
        case .timeToFirstToken: "首 token 延迟"
        case .none: "隐藏"
        }
    }
}

@MainActor
@Observable
public final class TokenBarSettings {
    public static let shared: TokenBarSettings = {
        #if DEBUG
        // Preview output must never edit the signed-in user's preferences.
        let environment = ProcessInfo.processInfo.environment
        if environment["TOKENBAR_DEMO_MODE"] == "1",
           let isolated = UserDefaults(suiteName: "com.wuruoye.TokenBar.Demo") {
            let preferences = TokenBarSettings(defaults: isolated)
            preferences.resetToDefaults()
            preferences.monitorsCodexMemory = false
            preferences.theme = .purple
            preferences.appearance.skin = environment["TOKENBAR_DEMO_SKIN"]
                .flatMap(TokenBarSkinID.init(rawValue:)) ?? .glass
            preferences.appearance.compact = environment["TOKENBAR_DEMO_COMPACT"] == "1"
            preferences.appearance.textureEnabled = environment["TOKENBAR_DEMO_TEXTURE"] != "0"
            preferences.showsClaude = environment["TOKENBAR_DEMO_SHOWS_CLAUDE"] != "0"
            preferences.showsGrok = environment["TOKENBAR_DEMO_SHOWS_GROK"] != "0"
            preferences.showsAntigravity = environment["TOKENBAR_DEMO_SHOWS_ANTIGRAVITY"] != "0"
            preferences.showsZCode = environment["TOKENBAR_DEMO_SHOWS_ZCODE"] == "1"
                || environment["TOKENBAR_DEMO_SCOPE"] == "zcode"
            preferences.showsWorkBuddy = environment["TOKENBAR_DEMO_SHOWS_WORKBUDDY"] == "1"
                || environment["TOKENBAR_DEMO_SCOPE"] == "workbuddy"
            return preferences
        }
        #endif
        return TokenBarSettings()
    }()
    public static let defaultTheme = TokenBarTheme.system
    public static let defaultRecentSessionCount = TokenBarRecentSessionCount.three
    public static let defaultRefreshInterval = TokenBarRefreshInterval.fiveMinutes
    public static let defaultStatisticsTimeZone = TokenBarStatisticsTimeZone.utc
    public static let defaultShowsClaude = true
    public static let defaultShowsGrok = true
    public static let defaultShowsAntigravity = true
    public static let defaultShowsZCode = true
    public static var defaultShowsWorkBuddy: Bool {
        let files = FileManager.default
        let config = ProcessInfo.processInfo.environment["WORKBUDDY_CONFIG_DIR"]
            ?? files.homeDirectoryForCurrentUser.appendingPathComponent(".workbuddy").path
        return files.fileExists(atPath: config) || files.fileExists(atPath: "/Applications/WorkBuddy.app")
    }
    public static let defaultUsesWeekdayWeeklyPacing = false
    public static let defaultQuotaGaugePointer = QuotaGaugePointer.swallow
    public static let defaultQuotaGaugeMount = QuotaGaugeMount.orbit
    public static let defaultQuotaGaugeOutline = QuotaGaugeOutline.bold
    public static let defaultShowsFullRequestContentOnHover = true
    public static let defaultMonitorsCodexMemory = true
    public static let defaultResetCelebration = TokenBarResetCelebration.off
    public static let defaultSyncEnabled = false
    public static let defaultSyncServerURL = ""
    public static let defaultStatusBarTopMetric = TokenBarStatusMetric.todayTokens
    public static let defaultStatusBarBottomMetric = TokenBarStatusMetric.weeklyRemaining
    public static let defaultShowsStatusBarSpeedChart = true
    public static let defaultDashboardSectionOrder: [TokenBarDashboardSection] = [
        .speed, .quota, .today, .recentSessions, .weeklyReset, .activity, .memory,
    ]
    public static let defaultHiddenDashboardSections: Set<TokenBarDashboardSection> = [.memory]
    public static var defaultSyncDeviceName: String {
        let name = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Mac" : name
    }

    public var theme: TokenBarTheme {
        didSet { self.defaults.set(self.theme.rawValue, forKey: self.keys.theme) }
    }

    /// Stored separately from the original accent. Switching skins must not
    /// change dashboard scope, visibility, timing, pricing or the sync identity.
    public var appearance: TokenBarAppearancePreferences {
        didSet {
            if self.appearance != oldValue {
                self.appearance.store(in: self.defaults, key: self.keys.appearance)
            }
        }
    }

    public var recentSessionCount: TokenBarRecentSessionCount {
        didSet { self.defaults.set(self.recentSessionCount.rawValue, forKey: self.keys.recentSessionCount) }
    }

    public var refreshInterval: TokenBarRefreshInterval {
        didSet { self.defaults.set(self.refreshInterval.rawValue, forKey: self.keys.refreshInterval) }
    }

    public var statusBarTopMetric: TokenBarStatusMetric {
        didSet { self.defaults.set(self.statusBarTopMetric.rawValue, forKey: self.keys.statusBarTopMetric) }
    }

    public var statusBarBottomMetric: TokenBarStatusMetric {
        didSet { self.defaults.set(self.statusBarBottomMetric.rawValue, forKey: self.keys.statusBarBottomMetric) }
    }

    public var showsStatusBarSpeedChart: Bool {
        didSet { self.defaults.set(self.showsStatusBarSpeedChart, forKey: self.keys.showsStatusBarSpeedChart) }
    }

    public var statisticsTimeZone: TokenBarStatisticsTimeZone {
        didSet {
            self.defaults.set(
                self.statisticsTimeZone.rawValue,
                forKey: self.keys.statisticsTimeZone)
        }
    }

    public var showsClaude: Bool {
        didSet {
            self.defaults.set(
                self.showsClaude,
                forKey: self.keys.showsClaude)
        }
    }

    public var showsGrok: Bool {
        didSet {
            self.defaults.set(
                self.showsGrok,
                forKey: self.keys.showsGrok)
        }
    }

    public var showsAntigravity: Bool {
        didSet {
            self.defaults.set(
                self.showsAntigravity,
                forKey: self.keys.showsAntigravity)
        }
    }

    public var showsZCode: Bool {
        didSet { self.defaults.set(self.showsZCode, forKey: self.keys.showsZCode) }
    }

    public var showsWorkBuddy: Bool {
        didSet { self.defaults.set(self.showsWorkBuddy, forKey: self.keys.showsWorkBuddy) }
    }

    public var usesWeekdayWeeklyPacing: Bool {
        didSet {
            self.defaults.set(
                self.usesWeekdayWeeklyPacing,
                forKey: self.keys.usesWeekdayWeeklyPacing)
        }
    }

    public var quotaGaugePointer: QuotaGaugePointer {
        didSet { self.defaults.set(self.quotaGaugePointer.rawValue, forKey: self.keys.quotaGaugePointer) }
    }

    public var quotaGaugeMount: QuotaGaugeMount {
        didSet { self.defaults.set(self.quotaGaugeMount.rawValue, forKey: self.keys.quotaGaugeMount) }
    }

    public var quotaGaugeOutline: QuotaGaugeOutline {
        didSet { self.defaults.set(self.quotaGaugeOutline.rawValue, forKey: self.keys.quotaGaugeOutline) }
    }

    public var showsFullRequestContentOnHover: Bool {
        didSet {
            self.defaults.set(
                self.showsFullRequestContentOnHover,
                forKey: self.keys.showsFullRequestContentOnHover)
        }
    }

    public var monitorsCodexMemory: Bool {
        didSet {
            self.defaults.set(
                self.monitorsCodexMemory,
                forKey: self.keys.monitorsCodexMemory)
        }
    }

    public var resetCelebration: TokenBarResetCelebration {
        didSet {
            self.defaults.set(
                self.resetCelebration.rawValue,
                forKey: self.keys.resetCelebration)
        }
    }

    public var syncEnabled: Bool {
        didSet { self.defaults.set(self.syncEnabled, forKey: self.keys.syncEnabled) }
    }

    public var syncServerURL: String {
        didSet { self.defaults.set(self.syncServerURL, forKey: self.keys.syncServerURL) }
    }

    public var syncDeviceName: String {
        didSet { self.defaults.set(self.syncDeviceName, forKey: self.keys.syncDeviceName) }
    }

    public private(set) var syncDeviceID: String

    public private(set) var dashboardSectionOrder: [TokenBarDashboardSection] {
        didSet {
            self.defaults.set(
                self.dashboardSectionOrder.map(\.rawValue),
                forKey: self.keys.dashboardSectionOrder)
        }
    }

    public private(set) var hiddenDashboardSections: Set<TokenBarDashboardSection> {
        didSet {
            self.defaults.set(
                TokenBarDashboardSection.allCases
                    .filter { self.hiddenDashboardSections.contains($0) }
                    .map(\.rawValue),
                forKey: self.keys.hiddenDashboardSections)
        }
    }

    public var visibleDashboardSections: [TokenBarDashboardSection] {
        self.dashboardSectionOrder.filter { self.isDashboardSectionVisible($0) }
    }

    public var recentSessionLimit: Int { self.recentSessionCount.rawValue }
    public var backgroundRefreshDuration: Duration { self.refreshInterval.duration }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keys: Keys

    public init(
        defaults: UserDefaults = .standard,
        keyPrefix: String = "TokenBar.settings")
    {
        self.defaults = defaults
        self.keys = Keys(prefix: keyPrefix)
        // Detect an upgrade before this initializer seeds identity and section keys.
        self.appearance = TokenBarAppearancePreferences.load(
            from: defaults, key: self.keys.appearance, prefix: keyPrefix)
        self.theme = defaults.string(forKey: self.keys.theme)
            .flatMap(TokenBarTheme.init(rawValue:)) ?? Self.defaultTheme
        self.recentSessionCount = TokenBarRecentSessionCount(
            rawValue: defaults.integer(forKey: self.keys.recentSessionCount)) ?? Self.defaultRecentSessionCount
        self.refreshInterval = TokenBarRefreshInterval(
            rawValue: defaults.integer(forKey: self.keys.refreshInterval)) ?? Self.defaultRefreshInterval
        self.statusBarTopMetric = defaults.string(forKey: self.keys.statusBarTopMetric)
            .flatMap(TokenBarStatusMetric.init(rawValue:)) ?? Self.defaultStatusBarTopMetric
        self.statusBarBottomMetric = defaults.string(forKey: self.keys.statusBarBottomMetric)
            .flatMap(TokenBarStatusMetric.init(rawValue:)) ?? Self.defaultStatusBarBottomMetric
        self.showsStatusBarSpeedChart = defaults.object(
            forKey: self.keys.showsStatusBarSpeedChart) as? Bool
            ?? Self.defaultShowsStatusBarSpeedChart
        self.statisticsTimeZone = defaults.string(forKey: self.keys.statisticsTimeZone)
            .flatMap(TokenBarStatisticsTimeZone.init(rawValue:)) ?? Self.defaultStatisticsTimeZone
        self.showsClaude = defaults.object(
            forKey: self.keys.showsClaude) as? Bool
            ?? Self.defaultShowsClaude
        self.showsGrok = defaults.object(
            forKey: self.keys.showsGrok) as? Bool
            ?? Self.defaultShowsGrok
        self.showsAntigravity = defaults.object(
            forKey: self.keys.showsAntigravity) as? Bool
            ?? Self.defaultShowsAntigravity
        self.showsZCode = defaults.object(forKey: self.keys.showsZCode) as? Bool
            ?? Self.defaultShowsZCode
        self.showsWorkBuddy = defaults.object(forKey: self.keys.showsWorkBuddy) as? Bool
            ?? Self.defaultShowsWorkBuddy
        self.usesWeekdayWeeklyPacing = defaults.object(
            forKey: self.keys.usesWeekdayWeeklyPacing) as? Bool
            ?? Self.defaultUsesWeekdayWeeklyPacing
        self.quotaGaugePointer = defaults.string(forKey: self.keys.quotaGaugePointer)
            .flatMap(QuotaGaugePointer.init(rawValue:)) ?? Self.defaultQuotaGaugePointer
        self.quotaGaugeMount = defaults.string(forKey: self.keys.quotaGaugeMount)
            .flatMap(QuotaGaugeMount.init(rawValue:)) ?? Self.defaultQuotaGaugeMount
        self.quotaGaugeOutline = defaults.string(forKey: self.keys.quotaGaugeOutline)
            .flatMap(QuotaGaugeOutline.init(rawValue:)) ?? Self.defaultQuotaGaugeOutline
        self.showsFullRequestContentOnHover = defaults.object(
            forKey: self.keys.showsFullRequestContentOnHover) as? Bool
            ?? Self.defaultShowsFullRequestContentOnHover
        self.monitorsCodexMemory = defaults.object(
            forKey: self.keys.monitorsCodexMemory) as? Bool
            ?? Self.defaultMonitorsCodexMemory
        self.resetCelebration = defaults.string(forKey: self.keys.resetCelebration)
            .flatMap(TokenBarResetCelebration.init(rawValue:)) ?? Self.defaultResetCelebration
        self.syncEnabled = defaults.object(forKey: self.keys.syncEnabled) as? Bool
            ?? Self.defaultSyncEnabled
        self.syncServerURL = defaults.string(forKey: self.keys.syncServerURL)
            ?? Self.defaultSyncServerURL
        self.syncDeviceName = defaults.string(forKey: self.keys.syncDeviceName)
            ?? Self.defaultSyncDeviceName
        let storedDeviceID = defaults.string(forKey: self.keys.syncDeviceID)
        self.syncDeviceID = storedDeviceID.flatMap { UUID(uuidString: $0) }?
            .uuidString.lowercased() ?? UUID().uuidString.lowercased()
        let storedOrder = defaults.array(forKey: self.keys.dashboardSectionOrder)?
            .compactMap { $0 as? String }
        self.dashboardSectionOrder = Self.normalizedDashboardSectionOrder(storedOrder)
        if let storedHidden = defaults.array(forKey: self.keys.hiddenDashboardSections) {
            self.hiddenDashboardSections = Set(storedHidden
                .compactMap { $0 as? String }
                .compactMap(TokenBarDashboardSection.init(rawValue:)))
        } else {
            self.hiddenDashboardSections = Self.defaultHiddenDashboardSections
        }
        defaults.set(self.syncDeviceID, forKey: self.keys.syncDeviceID)
        defaults.set(
            self.dashboardSectionOrder.map(\.rawValue),
            forKey: self.keys.dashboardSectionOrder)
        defaults.set(
            TokenBarDashboardSection.allCases
                .filter { self.hiddenDashboardSections.contains($0) }
                .map(\.rawValue),
            forKey: self.keys.hiddenDashboardSections)
    }

    public func isDashboardSectionVisible(_ section: TokenBarDashboardSection) -> Bool {
        !self.hiddenDashboardSections.contains(section)
    }

    public func setDashboardSection(_ section: TokenBarDashboardSection, isVisible: Bool) {
        guard self.isDashboardSectionVisible(section) != isVisible else { return }
        var hidden = self.hiddenDashboardSections
        if isVisible {
            hidden.remove(section)
        } else {
            hidden.insert(section)
        }
        self.hiddenDashboardSections = hidden
    }

    public func moveDashboardSection(_ section: TokenBarDashboardSection, by offset: Int) {
        guard let sourceIndex = self.dashboardSectionOrder.firstIndex(of: section) else { return }
        let (destinationIndex, overflow) = sourceIndex.addingReportingOverflow(offset)
        guard !overflow,
              self.dashboardSectionOrder.indices.contains(destinationIndex),
              destinationIndex != sourceIndex
        else { return }
        var order = self.dashboardSectionOrder
        order.remove(at: sourceIndex)
        order.insert(section, at: destinationIndex)
        self.dashboardSectionOrder = order
    }

    public func resetAppearance() {
        self.appearance = TokenBarAppearancePreferences()
        self.theme = Self.defaultTheme
    }

    public func resetToDefaults() {
        self.resetAppearance()
        self.recentSessionCount = Self.defaultRecentSessionCount
        self.refreshInterval = Self.defaultRefreshInterval
        self.statusBarTopMetric = Self.defaultStatusBarTopMetric
        self.statusBarBottomMetric = Self.defaultStatusBarBottomMetric
        self.showsStatusBarSpeedChart = Self.defaultShowsStatusBarSpeedChart
        self.statisticsTimeZone = Self.defaultStatisticsTimeZone
        self.showsClaude = Self.defaultShowsClaude
        self.showsGrok = Self.defaultShowsGrok
        self.showsAntigravity = Self.defaultShowsAntigravity
        self.showsZCode = Self.defaultShowsZCode
        self.showsWorkBuddy = Self.defaultShowsWorkBuddy
        self.usesWeekdayWeeklyPacing = Self.defaultUsesWeekdayWeeklyPacing
        self.quotaGaugePointer = Self.defaultQuotaGaugePointer
        self.quotaGaugeMount = Self.defaultQuotaGaugeMount
        self.quotaGaugeOutline = Self.defaultQuotaGaugeOutline
        self.showsFullRequestContentOnHover = Self.defaultShowsFullRequestContentOnHover
        self.monitorsCodexMemory = Self.defaultMonitorsCodexMemory
        self.resetCelebration = Self.defaultResetCelebration
        self.syncEnabled = Self.defaultSyncEnabled
        self.syncServerURL = Self.defaultSyncServerURL
        self.syncDeviceName = Self.defaultSyncDeviceName
        self.dashboardSectionOrder = Self.defaultDashboardSectionOrder
        self.hiddenDashboardSections = Self.defaultHiddenDashboardSections
    }

    private static func normalizedDashboardSectionOrder(_ storedValues: [String]?) -> [TokenBarDashboardSection] {
        let storedSections = storedValues?.compactMap(TokenBarDashboardSection.init(rawValue:)) ?? []
        var seen: Set<TokenBarDashboardSection> = []
        return (storedSections + Self.defaultDashboardSectionOrder).filter { seen.insert($0).inserted }
    }

    private struct Keys {
        let appearance: String
        let theme: String
        let recentSessionCount: String
        let refreshInterval: String
        let statusBarTopMetric: String
        let statusBarBottomMetric: String
        let showsStatusBarSpeedChart: String
        let statisticsTimeZone: String
        let showsClaude: String
        let showsGrok: String
        let showsAntigravity: String
        let showsZCode: String
        let showsWorkBuddy: String
        let usesWeekdayWeeklyPacing: String
        let quotaGaugePointer: String
        let quotaGaugeMount: String
        let quotaGaugeOutline: String
        let showsFullRequestContentOnHover: String
        let monitorsCodexMemory: String
        let resetCelebration: String
        let syncEnabled: String
        let syncServerURL: String
        let syncDeviceName: String
        let syncDeviceID: String
        let dashboardSectionOrder: String
        let hiddenDashboardSections: String

        init(prefix: String) {
            self.appearance = "\(prefix).appearance"
            self.theme = "\(prefix).theme"
            self.recentSessionCount = "\(prefix).recentSessionCount"
            self.refreshInterval = "\(prefix).refreshInterval"
            self.statusBarTopMetric = "\(prefix).statusBarTopMetric"
            self.statusBarBottomMetric = "\(prefix).statusBarBottomMetric"
            self.showsStatusBarSpeedChart = "\(prefix).showsStatusBarSpeedChart"
            self.statisticsTimeZone = "\(prefix).statisticsTimeZone"
            self.showsClaude = "\(prefix).showsClaude"
            self.showsGrok = "\(prefix).showsGrok"
            self.showsAntigravity = "\(prefix).showsAntigravity"
            self.showsZCode = "\(prefix).showsZCode"
            self.showsWorkBuddy = "\(prefix).showsWorkBuddy"
            self.usesWeekdayWeeklyPacing = "\(prefix).usesWeekdayWeeklyPacing"
            self.quotaGaugePointer = "\(prefix).quotaGaugePointer"
            self.quotaGaugeMount = "\(prefix).quotaGaugeMount"
            self.quotaGaugeOutline = "\(prefix).quotaGaugeOutline"
            self.showsFullRequestContentOnHover = "\(prefix).showsFullRequestContentOnHover"
            self.monitorsCodexMemory = "\(prefix).monitorsCodexMemory"
            self.resetCelebration = "\(prefix).resetCelebration"
            self.syncEnabled = "\(prefix).syncEnabled"
            self.syncServerURL = "\(prefix).syncServerURL"
            self.syncDeviceName = "\(prefix).syncDeviceName"
            self.syncDeviceID = "\(prefix).syncDeviceID"
            self.dashboardSectionOrder = "\(prefix).dashboardSectionOrder"
            self.hiddenDashboardSections = "\(prefix).hiddenDashboardSections"
        }
    }
}

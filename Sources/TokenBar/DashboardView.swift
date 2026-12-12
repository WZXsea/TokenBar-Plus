import AppKit
import Charts
import SwiftUI
import TokenBarCore

struct DashboardSummaryView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let defaultSections: [TokenBarDashboardSection] = [.speed, .quota, .today, .weeklyReset, .activity]

    @Bindable var model: DashboardModel
    @State private var filterStore = DashboardFilterStore()
    let showsClaude: Bool
    let showsGrok: Bool
    let showsAntigravity: Bool
    var showsZCode: Bool = false
    var showsWorkBuddy: Bool = false
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    var sections: [TokenBarDashboardSection] = DashboardSummaryView.defaultSections
    var onConnectWorkBuddy: (() -> Void)?
    var quotaPresentation: QuotaMenuPresentation?

    static func preferredHeight(
        quota: QuotaSnapshot?,
        providesQuota: Bool = true,
        platform: TokenPlatform = .codex,
        showsClaude: Bool,
        showsGrok: Bool,
        showsAntigravity: Bool,
        showsZCode: Bool = false,
        showsWorkBuddy: Bool = false,
        sections: [TokenBarDashboardSection] = DashboardSummaryView.defaultSections,
        workBuddyDetailsExpanded: Bool = false) -> CGFloat
    {
        DashboardLayout.headerHeight(
            showsClaude: showsClaude,
            showsGrok: showsGrok,
            showsAntigravity: showsAntigravity,
            showsZCode: showsZCode,
            showsWorkBuddy: showsWorkBuddy)
            + self.summarySections(sections, providesQuota: providesQuota, platform: platform).reduce(0) { total, section in
                total + (section == .activity
                    ? ActivitySummarySection.preferredHeight + 1
                    : DashboardSectionContentView.preferredHeight(
                        for: section, quota: quota, showsWeeklyUsage: sections.contains(.quota) && sections.contains(.weeklyReset),
                        providesQuota: providesQuota, platform: platform, workBuddyDetailsExpanded: workBuddyDetailsExpanded))
            }
    }

    var body: some View {
        VStack(spacing: 0) {
            DashboardHeaderView(
                model: self.model,
                showsClaude: self.showsClaude,
                showsGrok: self.showsGrok,
                showsAntigravity: self.showsAntigravity,
                showsZCode: self.showsZCode,
                showsWorkBuddy: self.showsWorkBuddy,
                accentColor: self.accentColor,
                onSelectScope: nil)
                .frame(height: DashboardLayout.headerHeight(
                    showsClaude: self.showsClaude,
                    showsGrok: self.showsGrok,
                    showsAntigravity: self.showsAntigravity,
                    showsZCode: self.showsZCode,
                    showsWorkBuddy: self.showsWorkBuddy))
                .background(SkinRowBackdrop(skin: self.skin, role: .header))
            ForEach(Self.summarySections(
                self.sections,
                providesQuota: self.model.providesQuota(for: self.model.scope.platform),
                platform: self.model.scope.platform), id: \.self)
            { section in
                if section == .activity {
                    DashboardSeparator().padding(.horizontal, 12).frame(height: 1)
                    ActivitySummarySection(
                        state: self.model.visibleActivity,
                        accentColor: self.accentColor,
                        showsChevron: false,
                        model: self.model,
                        platform: self.model.scope.platform,
                        filters: self.filterStore[self.model.scope])
                        .frame(height: ActivitySummarySection.preferredHeight)
                        .background(SkinRowBackdrop(skin: self.skin, role: .dashboard(.activity)))
                } else {
                    DashboardSectionContentView(
                        section: section,
                        model: self.model,
                        usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                        accentColor: self.accentColor,
                        filterStore: self.filterStore,
                        showsWeeklyUsage: self.sections.contains(.quota) && self.sections.contains(.weeklyReset),
                        onConnectWorkBuddy: self.onConnectWorkBuddy, quotaPresentation: self.quotaPresentation)
                        .background(SkinRowBackdrop(skin: self.skin, role: .dashboard(section)))
                }
            }
        }
        .background(Color.clear)
    }

    static func summarySections(
        _ sections: [TokenBarDashboardSection],
        providesQuota: Bool,
        platform: TokenPlatform = .codex) -> [TokenBarDashboardSection]
    {
        var seen: Set<TokenBarDashboardSection> = []
        return sections.filter { section in
            guard seen.insert(section).inserted else { return false }
            switch section {
            case .speed, .today, .activity: return true
            case .quota: return providesQuota
            case .weeklyReset:
                return providesQuota && platform != .workbuddy && !sections.contains(.quota)
            case .memory, .recentSessions: return false
            }
        }
    }
}

@MainActor @Observable
final class QuotaMenuPresentation {
    var openedAt: Date?
    var workBuddyDetailsExpanded = false
}

/// The independently hosted, fixed-height summary sections used by the menu.
struct DashboardSectionContentView: View {
    let section: TokenBarDashboardSection
    @Bindable var model: DashboardModel
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    let filterStore: DashboardFilterStore
    var showsResetCredits = true
    var showsWeeklyUsage = false
    var onConnectWorkBuddy: (() -> Void)?

    var quotaSettings: TokenBarSettings = .shared
    var quotaPresentation: QuotaMenuPresentation?
    var onWorkBuddyDetailsChanged: (() -> Void)?
    @State private var standaloneDetailsExpanded = false

    private var workBuddyDetailsExpanded: Bool {
        self.quotaPresentation?.workBuddyDetailsExpanded ?? self.standaloneDetailsExpanded
    }

    static func preferredHeight(
        for section: TokenBarDashboardSection,
        quota: QuotaSnapshot?,
        showsResetCredits: Bool = true,
        showsWeeklyUsage: Bool = false,
        providesQuota: Bool = true,
        platform: TokenPlatform = .codex, workBuddyDetailsExpanded: Bool = false) -> CGFloat
    {
        switch section {
        case .speed: SpeedSummarySection.preferredHeight + 1
        case .quota where platform == .workbuddy:
            WorkBuddyCreditsSection.preferredHeight(for: quota?.accountCredits, expanded: workBuddyDetailsExpanded) + 1
        case .quota:
            DashboardLayout.quotaHeight(quota: quota) + 1
                + (showsWeeklyUsage ? 40 : 0)
                - (!showsResetCredits && quota?.resetCredits != nil ? DashboardLayout.resetCreditsIncrement : 0)
        case .today:
            DashboardLayout.todayHeight + 1
                - (providesQuota && platform != .workbuddy ? 0 : DashboardLayout.todayQuotaUsageHeight)
        case .weeklyReset: DashboardLayout.weeklyResetActivityHeight + 1
        case .activity, .memory, .recentSessions: 0
        }
    }

    @ViewBuilder
    var body: some View {
        switch self.section {
        case .speed, .quota, .today, .weeklyReset:
            let platform = self.model.scope.platform
            let quota = self.model.quotaState(for: platform).value
            let height = Self.preferredHeight(
                for: self.section, quota: quota, showsResetCredits: self.showsResetCredits,
                showsWeeklyUsage: self.showsWeeklyUsage,
                providesQuota: self.model.providesQuota(for: platform), platform: platform,
                workBuddyDetailsExpanded: self.workBuddyDetailsExpanded)
            VStack(spacing: 0) {
                DashboardSeparator().padding(.horizontal, 12).frame(height: 1)
                self.sectionContent
                    .frame(height: height - 1, alignment: .top)
            }
            .frame(height: height, alignment: .top)
            .background(Color.clear)
        case .activity, .memory, .recentSessions:
            EmptyView()
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        let platform = self.model.scope.platform
        let quotaState = self.model.quotaState(for: platform)
        switch self.section {
        case .speed:
            SpeedSummarySection(
                snapshot: self.model.visibleActivitySnapshot,
                platform: platform,
                accentColor: self.accentColor,
                filters: self.filterStore[self.model.scope])
        case .quota where platform == .workbuddy:
            WorkBuddyCreditsSection(
                state: quotaState, reading: self.model.workBuddyCreditReading(), menuOpenedAt: self.quotaPresentation?.openedAt,
                dailyCharges: self.model.workBuddyDailyCharges(count: WorkBuddyDailyChargesSection.dayCount),
                statisticsTimeZone: self.model.historyTimeZone, accentColor: self.accentColor,
                expanded: self.workBuddyDetailsExpanded, onConnect: self.onConnectWorkBuddy, onToggle: {
                    if let presentation = self.quotaPresentation {
                        presentation.workBuddyDetailsExpanded.toggle()
                    } else {
                        self.standaloneDetailsExpanded.toggle()
                    }
                    self.onWorkBuddyDetailsChanged?()
                })
        case .quota:
            QuotaSummarySection(
                state: quotaState,
                platform: platform,
                usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                settings: self.quotaSettings,
                entrance: self.quotaPresentation?.openedAt,
                showsResetCredits: self.showsResetCredits,
                showsWeeklyUsage: self.showsWeeklyUsage,
                weeklyUsage: self.model.visibleActivitySnapshot?.weeklySinceReset,
                dayBreakdown: self.model.weeklyQuotaDayBreakdown(for: platform))
        case .today:
            TodaySummarySection(
                state: self.model.visibleActivity,
                weeklyQuotaUsage: self.model.weeklyQuotaUsageToday(for: platform),
                dayBreakdown: self.model.weeklyQuotaDayBreakdown(for: platform),
                showsQuotaUsage: self.model.providesQuota(for: platform) && platform != .workbuddy,
                usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                accentColor: self.accentColor)
        case .weeklyReset:
            WeeklyResetActivitySection(
                quota: quotaState.value,
                state: self.model.visibleActivity,
                usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                accentColor: self.accentColor)
        case .activity, .memory, .recentSessions:
            EmptyView()
        }
    }
}

struct SpeedSummarySection: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 176
    let snapshot: ActivitySnapshot?
    let platform: TokenPlatform
    let accentColor: Color
    @Bindable var filters: DashboardFilters

    private var selection: SpeedModelPresentation {
        SpeedModelPresentation(snapshot: self.snapshot, platform: self.platform, scope: self.filters.speedScope, model: self.filters.speedModel)
    }

    var body: some View {
        let selection = self.selection
        let presentation = selection.summary
        let colors = self.skin.modelSeriesColors(selection.models, classicAccent: self.accentColor, lead: self.skin.line)
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(SpeedSummaryPresentation.title(for: self.platform))
                    .font(self.skin.title(12))
                    .skinSectionTitle()
                Spacer()
                DashboardSegmentedPicker(title: "智能体", selection: self.$filters.speedScope,
                    choices: SpeedAgentScope.allCases, label: \.displayName)
                .frame(width: 112)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(presentation.latestSpeedValueText)
                    .font(self.skin.id == .paper ? .custom("Georgia-Bold", fixedSize: 26) : self.skin.dashboardMetric(26))
                    .monospacedDigit()
                    .foregroundStyle(presentation.latestSample == nil ? self.skin.secondary
                        : (self.skin.isClassic ? self.accentColor : self.skin.speed))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("tok/s").font(self.skin.body(11, weight: .medium)).foregroundStyle(self.skin.secondary)
                Spacer()
            }
            HStack {
                self.metric(self.filters.speedModel == nil ? "今日全体均速" : "样本均速",
                    value: self.filters.speedModel == nil ? presentation.todaySpeedText
                        : selection.sampleTokensPerSecond.map { SpeedSummaryPresentation.rateValueText($0) + " tok/s" } ?? "—")
                Spacer(minLength: 4)
                self.metric("首 token", value: presentation.latestFirstTokenText)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    self.modelButton(nil, label: "全部")
                    ForEach(selection.models, id: \.self) { model in
                        self.modelButton(model, label: model, color: colors[model])
                    }
                }
            }
            .frame(height: 18)
            SpeedTrendChartView(points: selection.points, colors: colors)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .frame(height: Self.preferredHeight, alignment: .topLeading)
        .onChange(of: selection.models, initial: true) { _, models in
            if self.snapshot != nil, let selected = self.filters.speedModel, !models.contains(selected) {
                self.filters.speedModel = nil
            }
        }
        .help(SpeedSummaryPresentation.helpText(for: self.platform))
    }

    private func modelButton(_ model: String?, label: String, color: Color? = nil) -> some View {
        Button { self.filters.speedModel = model } label: {
            HStack(spacing: 3) {
                if let color {
                    RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 2.5)
                        .fill(color)
                        .frame(width: 5, height: 5)
                }
                Text(label).font(self.skin.body(9, weight: self.filters.speedModel == model ? .semibold : .regular))
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .modifier(SpeedModelSelection(isSelected: self.filters.speedModel == model,
                accentColor: self.accentColor))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.map { "查看 \($0) 速率" } ?? "查看全部模型速率")
        .accessibilityAddTraits(self.filters.speedModel == model ? .isSelected : [])
    }

    private func metric(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title).font(self.skin.body(10)).foregroundStyle(self.skin.secondary)
            Text(value).font(self.skin.dashboardMetric(10.5, weight: .medium))
                .monospacedDigit().lineLimit(1)
        }
    }
}

private struct SpeedModelSelection: ViewModifier {
    @Environment(\.tokenBarSkin) private var skin
    let isSelected: Bool
    let accentColor: Color

    func body(content: Content) -> some View {
        if self.skin.isClassic {
            content.background(self.isSelected ? self.accentColor.opacity(0.13) : Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 4))
        } else {
            content.skinSelection(self.isSelected)
                .background {
                    if !self.isSelected, !self.skin.usesUnderline {
                        TokenBarSkinShape(skin: self.skin, radius: self.skin.controlRadius).fill(self.skin.surface)
                    }
                }
        }
    }
}

enum DashboardLayout {
    static let headerHeight: CGFloat = 64
    static let compactHeaderHeight: CGFloat = 28
    private static let unavailableQuotaHeight: CGFloat = 48
    static let resetCreditsIncrement: CGFloat = 24
    static let todayHeight: CGFloat = 112
    static let todayQuotaUsageHeight: CGFloat = 18
    static let weeklyResetActivityHeight: CGFloat = 64

    static func headerHeight(
        showsClaude: Bool,
        showsGrok: Bool,
        showsAntigravity: Bool,
        showsZCode: Bool = false,
        showsWorkBuddy: Bool = false) -> CGFloat
    {
        DashboardScope.visibleScopes(
            showsClaude: showsClaude,
            showsGrok: showsGrok,
            showsAntigravity: showsAntigravity,
            showsZCode: showsZCode,
            showsWorkBuddy: showsWorkBuddy).count > 1
            ? self.headerHeight
            : self.compactHeaderHeight
    }

    static func gaugeSize(for quota: QuotaSnapshot) -> CGFloat {
        quota.weekly != nil && quota.session != nil ? 116 : 98
    }

    static let dayLegendHeight: CGFloat = 18

    static func showsDayLegend(for quota: QuotaSnapshot) -> Bool {
        guard let weekly = quota.weekly else { return false }
        return weekly.usageKnown && weekly.usedPercent.isFinite
    }

    static func quotaHeight(quota: QuotaSnapshot?) -> CGFloat {
        let creditHeight = quota?.resetCredits == nil ? 0 : self.resetCreditsIncrement
        guard let quota, quota.weekly != nil || quota.session != nil else {
            return self.unavailableQuotaHeight + creditHeight
        }
        // Header, its spacing and the two vertical insets surround the fixed-size dial.
        return 36 + self.gaugeSize(for: quota) + (self.showsDayLegend(for: quota) ? self.dayLegendHeight + 4 : 0) + creditHeight
    }
}

struct DashboardHeaderView: View {
    @Environment(\.tokenBarSkin) private var skin
    @Bindable var model: DashboardModel
    let showsClaude: Bool
    let showsGrok: Bool
    let showsAntigravity: Bool
    var showsZCode: Bool = false
    var showsWorkBuddy: Bool = false
    let accentColor: Color
    let onSelectScope: ((DashboardScope) -> Void)?

    var body: some View {
        let scopes = DashboardScope.visibleScopes(
            showsClaude: self.showsClaude,
            showsGrok: self.showsGrok,
            showsAntigravity: self.showsAntigravity,
            showsZCode: self.showsZCode,
            showsWorkBuddy: self.showsWorkBuddy)
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("TokenBar")
                    .font(self.skin.title(13))
                Spacer()
                if self.model.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                }
                Image(systemName: "clock")
                    .font(self.skin.body(9))
                    .foregroundStyle(self.skin.tertiary)
                    .help(self.updatedText)
                    .accessibilityLabel(self.updatedText)
            }

            if scopes.count > 1 {
                DashboardScopeSelector(
                    selection: self.model.scope,
                    scopes: scopes,
                    accentColor: self.accentColor)
                { scope in
                    if let onSelectScope = self.onSelectScope {
                        onSelectScope(scope)
                    } else {
                        self.model.scope = scope
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    private var updatedText: String {
        guard let date = self.model.activitySnapshot?.generatedAt else {
            return self.model.activity.isRefreshing ? "正在刷新…" : "等待数据"
        }
        return "更新于\(date.compactPastText)"
    }
}

private struct DashboardScopeSelector: View {
    @Environment(\.tokenBarSkin) private var skin
    let selection: DashboardScope
    let scopes: [DashboardScope]
    let accentColor: Color
    let onSelect: (DashboardScope) -> Void

    // Keep the tabs on one line. Reserve the longer labels' natural width
    // before sharing spare space, even when the skin uses monospaced text.
    private func minimumWidth(for scope: DashboardScope) -> CGFloat? {
        guard self.scopes.count > 4 else { return nil }
        let font = self.skin.typeface == "mono"
            ? NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
            : NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        return ceil((scope.displayName as NSString).size(withAttributes: [.font: font]).width) + 6
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(self.scopes) { scope in
                Text(scope.displayName)
                    .font(self.skin.body(10.5, weight: self.selection == scope ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(minWidth: self.minimumWidth(for: scope), maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .modifier(DashboardScopeSelection(isSelected: self.selection == scope,
                        accentColor: self.accentColor))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard self.selection != scope else { return }
                        var transaction = Transaction(animation: nil)
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            self.onSelect(scope)
                        }
                    }
                    .accessibilityAddTraits(self.selection == scope ? .isSelected : [])
            }
        }
        .padding(2)
        .background {
            if self.skin.isClassic {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.secondary.opacity(0.11))
            } else if !self.skin.usesUnderline {
                let shape = TokenBarSkinShape(skin: self.skin, radius: self.skin.controlRadius)
                shape.fill(self.skin.surface)
                    .overlay(shape.strokeBorder(self.skin.border, lineWidth: self.skin.borderWidth))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("平台")
    }
}

private struct DashboardScopeSelection: ViewModifier {
    @Environment(\.tokenBarSkin) private var skin
    let isSelected: Bool
    let accentColor: Color

    func body(content: Content) -> some View {
        if self.skin.isClassic {
            content
                .foregroundStyle(self.isSelected ? Color.primary : Color.secondary)
                .background {
                    if self.isSelected {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(self.accentColor.opacity(0.18))
                    }
                }
        } else {
            content.skinSelection(self.isSelected)
        }
    }
}

struct QuotaPlanBadgePresentation: Equatable {
    enum Style: Equatable {
        case premium
        case standard
    }

    let title: String
    let style: Style
    let helpText: String

    init?(snapshot: QuotaSnapshot?) {
        guard let snapshot, let title = snapshot.planDisplayName else { return nil }
        let label: String
        switch title.lowercased() {
        case "pro", "google ai pro", "google ai pro (paid)": label = "PRO"
        case "plus", "google ai plus": label = "PLUS"
        case "google ai ultra": label = "ULTRA"
        case "google ai ultra lite", "google ai ultra (lite)": label = "ULTRA LITE"
        case "google ai pro (trial)": label = "PRO TRIAL"
        case "google ai free": label = "Free"
        case "gemini enterprise": label = "Enterprise"
        default: label = title
        }
        self.title = label
        self.style = ["PRO", "ULTRA", "ULTRA LITE"].contains(label) ? .premium : .standard
        let rawDetail = snapshot.planType.flatMap { $0 == title ? nil : " · \($0)" }
        self.helpText = "套餐：\(title)" + (rawDetail ?? "")
    }
}

struct QuotaPlanBadge: View {
    @Environment(\.tokenBarSkin) private var skin
    let presentation: QuotaPlanBadgePresentation

    var body: some View {
        Group {
            if !self.skin.isClassic {
                let isPremium = self.presentation.style == .premium
                let shape = TokenBarSkinShape(skin: self.skin, radius: self.skin.controlRadius)
                HStack(spacing: 3) {
                    if isPremium { Image(systemName: "crown.fill").font(self.skin.body(8, weight: .semibold)) }
                    Text(self.presentation.title).font(self.skin.body(9, weight: .semibold))
                }
                .foregroundStyle(isPremium ? self.skin.badge : self.skin.secondary)
                .padding(.horizontal, 6)
                .frame(height: 17)
                .background(shape.fill(isPremium ? self.skin.badge.opacity(0.12) : self.skin.surface))
                .overlay(shape.strokeBorder(self.skin.border, lineWidth: self.skin.borderWidth))
            } else if self.presentation.style == .premium {
                HStack(spacing: 3) {
                    Image(systemName: "crown.fill")
                        .font(self.skin.body(8, weight: .semibold))
                    Text(self.presentation.title)
                        .font(self.skin.dashboardMetric(9, weight: .heavy))
                }
                .foregroundStyle(Color(red: 0.31, green: 0.20, blue: 0.04))
                .padding(.horizontal, 6)
                .frame(height: 17)
                .background(LinearGradient(
                    colors: [Color(red: 1, green: 0.94, blue: 0.70),
                             Color(red: 0.91, green: 0.69, blue: 0.27),
                             Color(red: 1, green: 0.88, blue: 0.54)],
                    startPoint: .topLeading, endPoint: .bottomTrailing), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
            } else {
                Text(self.presentation.title)
                    .font(self.skin.body(9, weight: .medium))
                    .foregroundStyle(self.skin.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 17)
                    .background(Color.secondary.opacity(0.10), in: Capsule())
            }
        }
        .lineLimit(1)
        .help(self.presentation.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("套餐：\(self.presentation.title)")
    }
}

private struct QuotaSummarySection: View {
    @Environment(\.tokenBarSkin) private var skin
    let state: DashboardSourceState<QuotaSnapshot>
    let platform: TokenPlatform
    let usesWeekdayWeeklyPacing: Bool
    let settings: TokenBarSettings
    let entrance: Date?
    var showsResetCredits = true
    var showsWeeklyUsage = false
    var weeklyUsage: ActivityRangeSummary?
    var dayBreakdown: WeeklyQuotaDayBreakdown?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("额度")
                    .font(self.skin.title(12))
                    .skinSectionTitle()
                if let plan = QuotaPlanBadgePresentation(snapshot: self.state.value) {
                    QuotaPlanBadge(presentation: plan)
                        .frame(height: 14)
                }
                Spacer()
                if self.platform == .antigravity, let error = self.state.errorMessage {
                    HStack(spacing: 4) {
                        if let sample = self.state.value {
                            Text("上次采样 \(sample.updatedAt.compactQuotaTimeText)")
                                .foregroundStyle(self.skin.secondary)
                        }
                        Text("刷新失败").foregroundStyle(self.skin.isClassic ? .orange : self.skin.warning)
                    }
                    .font(self.skin.body(10))
                    .lineLimit(1)
                    .help(error)
                } else if let snapshot = self.state.value, snapshot.origin == .antigravityCLI {
                    Text("CLI · \(snapshot.updatedAt.compactQuotaTimeText)")
                        .font(self.skin.body(10))
                        .foregroundStyle(self.skin.secondary)
                        .help(self.sampleText(snapshot))
                } else if self.state.errorMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(self.skin.body(10))
                        .foregroundStyle(self.skin.isClassic ? .orange : self.skin.warning)
                        .help(self.state.errorMessage ?? "额度刷新失败")
                }
            }

            if let snapshot = self.state.value, snapshot.weekly != nil || snapshot.session != nil {
                QuotaDialReadout(snapshot: snapshot, days: self.dayBreakdown,
                    weekdaysOnly: self.usesWeekdayWeeklyPacing, settings: self.settings,
                    entrance: self.entrance, showsCachedReset: self.showsCachedReset,
                    distinguishesExpiredReset: self.platform == .antigravity)
            } else {
                InlinePlaceholder(text: self.state.isRefreshing ? "正在加载额度…" : "额度待获取")
            }

            if self.showsWeeklyUsage {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("重置以来").foregroundStyle(self.skin.secondary)
                        Spacer()
                        if let totals = self.validWeeklyUsage?.totals {
                            Text("\(totals.tokens.total.compactCount) token")
                                .font(self.skin.dashboardMetric(10.5, weight: .medium, classicDesign: .default))
                                .monospacedDigit()
                            Text(totals.costUsd.costText(tokenTotal: totals.tokens.total))
                                .font(self.skin.dashboardMetric(10.5, weight: .regular, classicDesign: .default))
                                .foregroundStyle(self.skin.cost)
                        }
                    }
                    if let totals = self.validWeeklyUsage?.totals {
                        Text("\(totals.sessionCount) 个会话 · \(totals.requestCount) 轮")
                            .foregroundStyle(self.skin.secondary)
                    } else {
                        InlinePlaceholder(text: "重置后的用量待获取")
                    }
                }
                .font(self.skin.body(10.5))
                .frame(height: 32, alignment: .center)
            }
            if self.showsResetCredits, let resetCredits = self.state.value?.resetCredits {
                ResetCreditsRow(snapshot: resetCredits)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .help(self.state.value.map(self.sampleText) ?? "额度数据待获取")
    }

    private var validWeeklyUsage: ActivityRangeSummary? {
        WeeklyResetUsagePresentation.summary(quota: self.state.value, usage: self.weeklyUsage)
    }

    private var showsCachedReset: Bool {
        self.platform == .antigravity && self.state.errorMessage != nil
    }

    private func sampleText(_ snapshot: QuotaSnapshot) -> String {
        let age = snapshot.updatedAt.compactPastText
        switch snapshot.origin {
        case .antigravityCLI:
            return "Antigravity CLI · 采样于\(age)"
        case .claudeDesktop:
            return "Claude Desktop · \(age)"
        case .liveProvider:
            if self.platform == .antigravity { return "Antigravity · 采样于\(age)" }
            return "Anthropic · \(age)"
        case nil:
            return "采样于\(age)"
        }
    }
}

private struct ResetCreditsRow: View {
    @Environment(\.tokenBarSkin) private var skin
    let snapshot: QuotaResetCreditsSnapshot

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.counterclockwise.circle")
                .font(self.skin.body(10.5, weight: .medium))
                .foregroundStyle(self.skin.secondary)
            Text("额外重置")
                .font(self.skin.body(11.5, weight: .medium))
            Spacer()
            Text(self.countText)
                .font(self.skin.dashboardMetric(11.5))
                .monospacedDigit()
            if let expiration = self.snapshot.nextExpiresAt {
                Text("· \(expiration.compactFutureText)到期")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
            }
            Image(systemName: "chevron.right")
                .font(self.skin.body(9, weight: .semibold))
                .foregroundStyle(self.skin.tertiary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("额外重置，\(self.countText)，展开查看全部记录")
        .help(ResetCreditsDetailPresentation.countText(self.snapshot) + "；展开查看全部记录")
    }

    private var countText: String {
        "可用 \(self.snapshot.availableCount) 次"
    }
}

struct ResetCreditsMenuRowView: View {
    static let preferredHeight = DashboardLayout.resetCreditsIncrement
    let snapshot: QuotaResetCreditsSnapshot

    var body: some View {
        ResetCreditsRow(snapshot: self.snapshot)
            .padding(.horizontal, 16)
            .frame(height: Self.preferredHeight)
    }
}

enum ResetCreditsDetailPresentation {
    static func hasInventory(_ snapshot: QuotaResetCreditsSnapshot) -> Bool {
        !snapshot.credits.isEmpty || snapshot.serverAvailableCount != nil
    }

    static func countText(_ snapshot: QuotaResetCreditsSnapshot) -> String {
        let available = "可用 \(snapshot.availableCount) 次"
        return self.hasInventory(snapshot) ? available + " / 共 \(snapshot.credits.count) 次" : available
    }

    static func title(for credit: QuotaResetCredit, index: Int, sampledAt: Date) -> String {
        "记录 \(index + 1) · \(self.statusText(for: credit, sampledAt: sampledAt))"
    }

    static func statusText(for credit: QuotaResetCredit, sampledAt: Date) -> String {
        switch credit.effectiveStatus(at: sampledAt) {
        case "available": "可用"
        case "used", "redeemed", "consumed": "已使用"
        case "expired": "已到期"
        case "revoked": "已撤销"
        default: credit.status.isEmpty ? "状态待获取" : credit.status
        }
    }

    static func expirationText(for credit: QuotaResetCredit) -> String {
        credit.expiresAt.map { "到期：\(self.timestampText($0))" } ?? "到期时间：服务端留空"
    }

    static func timestampText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return formatter.string(from: date)
    }

    static func emptyText(_ snapshot: QuotaResetCreditsSnapshot) -> String {
        self.hasInventory(snapshot)
            ? "服务端本次返回 0 条重置记录。"
            : "当前缓存保留可用次数；刷新后获取全部条目。"
    }
}

struct ResetCreditsDetailHeaderView: View {
    @Environment(\.tokenBarSkin) private var skin
    let snapshot: QuotaResetCreditsSnapshot

    static func preferredHeight(for snapshot: QuotaResetCreditsSnapshot) -> CGFloat {
        self.showsServerCount(snapshot) ? 68 : 52
    }

    static func showsServerCount(_ snapshot: QuotaResetCreditsSnapshot) -> Bool {
        snapshot.serverAvailableCount.map { $0 != snapshot.availableCount } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("额外重置")
                .font(self.skin.body(13, weight: .semibold))
            Text(ResetCreditsDetailPresentation.countText(self.snapshot))
                .font(self.skin.body(11, weight: .medium))
            if Self.showsServerCount(self.snapshot), let count = self.snapshot.serverAvailableCount {
                Text("服务端标记可用 \(count) 次；上方为采样时仍有效的次数。")
                    .font(self.skin.body(9.5))
                    .foregroundStyle(self.skin.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .frame(height: Self.preferredHeight(for: self.snapshot), alignment: .center)
    }
}

struct ResetCreditDetailEntryView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 48
    let credit: QuotaResetCredit
    let index: Int
    let sampledAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ResetCreditsDetailPresentation.title(for: self.credit, index: self.index, sampledAt: self.sampledAt))
                .font(self.skin.body(11.5, weight: .medium))
                .foregroundStyle(self.credit.isAvailable(at: self.sampledAt)
                    ? (self.skin.isClassic ? Color.green : self.skin.success) : self.skin.primary)
                .lineLimit(1)
            Text(ResetCreditsDetailPresentation.expirationText(for: self.credit))
                .font(self.skin.body(10))
                .foregroundStyle(self.skin.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .frame(height: Self.preferredHeight, alignment: .center)
        .accessibilityElement(children: .combine)
        .help("服务端状态：\(self.credit.status)\n\(ResetCreditsDetailPresentation.expirationText(for: self.credit))")
    }
}

struct ResetCreditsDetailEmptyView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 48
    let snapshot: QuotaResetCreditsSnapshot

    var body: some View {
        Text(ResetCreditsDetailPresentation.emptyText(self.snapshot))
            .font(self.skin.body(10.5))
            .foregroundStyle(self.skin.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: Self.preferredHeight)
    }
}

struct ResetCreditsDetailFooterView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 28
    let sampledAt: Date

    var body: some View {
        Text("本次返回的全部记录 · 采样：\(ResetCreditsDetailPresentation.timestampText(self.sampledAt))")
            .font(self.skin.body(9.5))
            .foregroundStyle(self.skin.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: Self.preferredHeight)
    }
}

/// Uses the same header, rows and footer as the native detail submenu.
struct ResetCreditsDetailView: View {
    static let preferredWidth: CGFloat = 384
    let snapshot: QuotaResetCreditsSnapshot
    let sampledAt: Date

    static func preferredHeight(for snapshot: QuotaResetCreditsSnapshot) -> CGFloat {
        ResetCreditsDetailHeaderView.preferredHeight(for: snapshot) + 2
            + CGFloat(max(1, snapshot.credits.count)) * ResetCreditDetailEntryView.preferredHeight
            + ResetCreditsDetailFooterView.preferredHeight
    }

    var body: some View {
        VStack(spacing: 0) {
            ResetCreditsDetailHeaderView(snapshot: self.snapshot)
            DashboardSeparator().frame(height: 1)
            if self.snapshot.credits.isEmpty {
                ResetCreditsDetailEmptyView(snapshot: self.snapshot)
            } else {
                ForEach(Array(self.snapshot.credits.enumerated()), id: \.offset) { index, credit in
                    ResetCreditDetailEntryView(credit: credit, index: index, sampledAt: self.sampledAt)
                }
            }
            DashboardSeparator().frame(height: 1)
            ResetCreditsDetailFooterView(sampledAt: self.sampledAt)
        }
        .frame(width: Self.preferredWidth, height: Self.preferredHeight(for: self.snapshot))
    }
}

private struct WeeklyResetActivitySection: View {
    @Environment(\.tokenBarSkin) private var skin
    let quota: QuotaSnapshot?
    let state: DashboardSourceState<ActivitySnapshot>
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color

    private var pacing: WeeklyQuotaPacing? {
        guard let quota,
              let weekly = quota.weekly,
              let reset = weekly.resetsAt,
              reset > Date()
        else {
            return nil
        }
        return weekly.weeklyPacing(
            at: quota.updatedAt,
            weekdaysOnly: self.usesWeekdayWeeklyPacing)
    }

    private var summary: ActivityRangeSummary? {
        WeeklyResetUsagePresentation.summary(quota: self.quota, usage: self.state.value?.weeklySinceReset)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("每周重置以来")
                    .font(self.skin.title(12))
                    .skinSectionTitle()
                Spacer()
                if let totals = self.summary?.totals {
                    Text(totals.tokens.total.compactCount)
                        .font(self.skin.dashboardMetric(16))
                        .monospacedDigit()
                    Text("token")
                        .font(self.skin.body(10.5))
                        .foregroundStyle(self.skin.secondary)
                }
            }

            TokenStackedBar(
                tokens: self.summary?.totals.tokens ?? .zero,
                accentColor: self.accentColor)

            if let totals = self.summary?.totals {
                HStack {
                    Text(
                        "\(totals.sessionCount) 个会话 · \(totals.requestCount) 轮")
                    Spacer(minLength: 6)
                    Text(totals.costUsd.costText(tokenTotal: totals.tokens.total))
                        .font(self.skin.dashboardMetric(10.5, classicDesign: .monospaced))
                        .foregroundStyle(self.skin.cost)
                }
                .font(self.skin.body(10.5))
                .foregroundStyle(self.skin.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
            } else {
                InlinePlaceholder(text: self.placeholderText)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .help(self.summary.map { "缓存 \($0.totals.tokens.cachePercentageText) · " + self.performanceText($0.totals) } ?? self.placeholderText)
    }

    private var placeholderText: String {
        if self.pacing == nil {
            return "等待有效的每周重置周期…"
        }
        if self.state.isRefreshing {
            return "正在统计重置后的用量…"
        }
        return self.state.errorMessage ?? "每周重置后的用量待获取"
    }

    private func performanceText(_ totals: ActivityTotals) -> String {
        totals.menuPerformanceText.map { "\($0) · " } ?? ""
    }
}

private struct TodaySummarySection: View {
    @Environment(\.tokenBarSkin) private var skin
    let state: DashboardSourceState<ActivitySnapshot>
    let weeklyQuotaUsage: WeeklyQuotaDailyUsage?
    var dayBreakdown: WeeklyQuotaDayBreakdown?
    var showsQuotaUsage = true
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let totals = self.state.value?.today {
                HStack(alignment: .firstTextBaseline) {
                    Text("今日")
                        .font(self.skin.title(12))
                        .skinSectionTitle()
                    Spacer()
                    Text(totals.tokens.total.compactCount)
                        .font(self.skin.dashboardMetric(20))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("token")
                        .font(self.skin.body(10.5))
                        .foregroundStyle(self.skin.secondary)
                    Text(totals.costUsd.costText(tokenTotal: totals.tokens.total))
                        .font(self.skin.dashboardMetric(11, classicDesign: .monospaced))
                        .foregroundStyle(self.skin.cost)
                }

                if self.showsQuotaUsage {
                    HStack(spacing: 4) {
                        Text(self.weeklyQuotaUsage == nil && self.dayBreakdown?.wasAdjustedForQuotaCorrection == true ? "今日估算周额度" : "今日已用周额度")
                            .foregroundStyle(self.skin.secondary)
                        Text(QuotaDayText.value(self.weeklyQuotaUsage?.usedPercentagePoints ?? self.dayBreakdown?.todayUsedPercentagePoints,
                            partial: self.weeklyQuotaUsage?.isPartial ?? self.dayBreakdown?.todayIsPartial ?? false,
                            adjusted: self.weeklyQuotaUsage == nil && self.dayBreakdown?.wasAdjustedForQuotaCorrection == true,
                            unknown: "待记录"))
                            .font(self.skin.dashboardMetric(10, weight: .medium, classicDesign: .default))
                            .foregroundStyle(self.skin.isClassic ? self.accentColor : self.skin.accent)
                            .monospacedDigit()
                        Spacer()
                    }
                    .font(self.skin.body(10))
                    .help("占完整周额度的比例，按统计日累计已记录增量，包含当日重置前的用量；表盘仅统计本周期。≥ 表示当天的部分记录，≈ 表示校正估算。")
                }

                TokenStackedBar(tokens: totals.tokens, accentColor: self.accentColor)

                ActivityTotalsBreakdown(
                    totals: totals,
                    performanceText: totals.menuPerformanceText
                        ?? self.state.value?.menuPerformanceText,
                    accentColor: self.accentColor,
                    showsBar: false,
                    showsMetadata: false,
                    showsTotalCost: false,
                    showsCachePercentage: true)
            } else {
                HStack {
                    Text("今日")
                        .font(self.skin.title(12))
                        .skinSectionTitle()
                    Spacer()
                    InlinePlaceholder(text: self.state.isRefreshing ? "正在扫描使用记录…" : "等待今日使用记录")
                }
                TokenStackedBar(tokens: .zero, accentColor: self.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .help(self.showsQuotaUsage ? self.weeklyQuotaUsage?.menuHelpText ?? "今日使用量" : "今日使用量")
    }
}

struct WeeklyQuotaUsageLabel: View {
    @Environment(\.tokenBarSkin) private var skin
    let usage: WeeklyQuotaDailyUsage
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    var leadingSeparator = false

    var body: some View {
        HStack(spacing: 3) {
            Text(self.leadingSeparator ? "· 每周额度" : "每周额度")
                .font(self.skin.body(10.5))
                .foregroundStyle(self.skin.secondary)
            Text(self.usage.menuValueText)
                .font(self.skin.dashboardMetric(11))
                .monospacedDigit()
                .foregroundStyle(self.tint)
        }
        .help(self.helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "今日已用每周额度 \(self.usage.menuValueText)")
    }

    // 匀速消耗周额度时单日应占的百分点：按 5 个工作日或 7 天平摊
    private var evenDailyShare: Double {
        100 / (self.usesWeekdayWeeklyPacing ? 5.0 : 7.0)
    }

    private var tint: Color {
        switch self.usage.usedPercentagePoints / self.evenDailyShare {
        case ..<0.85: self.skin.isClassic ? TokenBarPalette.mint : self.skin.success
        case ..<1.25: self.skin.isClassic ? self.accentColor : self.skin.accent
        case ..<2: self.skin.isClassic ? .orange : self.skin.warning
        default: self.skin.isClassic ? .red : self.skin.danger
        }
    }

    private var helpText: String {
        let share = self.evenDailyShare.formatted(.number.precision(.fractionLength(0 ... 1)))
        let pace = self.usesWeekdayWeeklyPacing
            ? "按工作日均摊，每天约 \(share) 个百分点。"
            : "按自然日均摊，每天约 \(share) 个百分点。"
        return self.usage.menuHelpText + pace
    }
}

struct ActivityTotalsBreakdown: View {
    @Environment(\.tokenBarSkin) private var skin
    let totals: ActivityTotals
    let performanceText: String?
    let accentColor: Color
    var showsBar = true
    var showsMetadata = true
    var showsTotalCost = true
    var showsCachePercentage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if self.showsBar {
                TokenStackedBar(tokens: self.totals.tokens, accentColor: self.accentColor)
            }

            HStack(spacing: 16) {
                TokenLegend(
                    label: "输入",
                    value: self.totals.tokens.displayedInput,
                    costUsd: self.totals.tokenCosts?.displayedInput,
                    color: self.skin.isClassic ? self.accentColor : self.skin.input)
                TokenLegend(
                    label: "输出",
                    value: self.totals.tokens.output,
                    costUsd: self.totals.tokenCosts?.output,
                    color: self.skin.isClassic ? TokenBarPalette.blue : self.skin.output)
            }
            HStack(spacing: 16) {
                TokenLegend(
                    label: self.showsCachePercentage ? "缓存 \(self.totals.tokens.cachePercentageText)" : "缓存",
                    value: self.totals.tokens.displayedCache,
                    costUsd: self.totals.tokenCosts?.displayedCache,
                    color: self.skin.isClassic ? TokenBarPalette.mint : self.skin.cache)
                    .help("命中率为缓存读取量占全部输入 token 的比例。")
                TokenLegend(
                    label: "推理",
                    value: self.totals.tokens.reasoning,
                    costUsd: self.totals.tokenCosts?.reasoning,
                    color: self.skin.isClassic ? TokenBarPalette.orange : self.skin.reasoning)
            }

            if self.showsMetadata || self.showsTotalCost {
            HStack {
                if self.showsMetadata {
                    Text(self.metadataText)
                }
                Spacer()
                if self.showsTotalCost {
                    Text(self.totals.costUsd.costText(tokenTotal: self.totals.tokens.total))
                        .font(self.skin.dashboardMetric(10.5, classicDesign: .monospaced))
                        .foregroundStyle(self.skin.cost)
                }
            }
            .font(self.skin.body(10.5))
            .foregroundStyle(self.skin.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .help(self.metadataText)
            }
        }
    }

    private var metadataText: String {
        "缓存 \(self.totals.tokens.cachePercentageText) · " + self.performanceSuffix
            + "\(self.totals.sessionCount) 个会话 · \(self.totals.requestCount) 轮"
    }

    private var performanceSuffix: String {
        self.performanceText.map { "\($0) · " } ?? ""
    }
}

private struct TokenStackedBar: View {
    @Environment(\.tokenBarSkin) private var skin
    let tokens: TokenBreakdown
    let accentColor: Color

    private var components: [TokenComponent] {
        [
            TokenComponent(id: "input", value: self.tokens.displayedInput,
                color: self.skin.isClassic ? self.accentColor : self.skin.input),
            TokenComponent(id: "output", value: self.tokens.output,
                color: self.skin.isClassic ? TokenBarPalette.blue : self.skin.output),
            TokenComponent(
                id: "cache",
                value: self.tokens.displayedCache,
                color: self.skin.isClassic ? TokenBarPalette.mint : self.skin.cache),
            TokenComponent(id: "reasoning", value: self.tokens.reasoning,
                color: self.skin.isClassic ? TokenBarPalette.orange : self.skin.reasoning),
        ].filter { $0.value > 0 }
    }

    var body: some View {
        GeometryReader { proxy in
            let track = RoundedRectangle(cornerRadius: self.skin.isClassic ? 4 : self.skin.barRadius)
            ZStack(alignment: .leading) {
                track.fill(self.skin.isClassic ? Color.secondary.opacity(0.16) : self.skin.track)
                if self.tokens.total > 0 {
                    HStack(spacing: 1) {
                        ForEach(self.components) { component in
                            Rectangle()
                                .fill(component.color)
                                .frame(
                                    width: max(
                                        1,
                                        (proxy.size.width - CGFloat(max(0, self.components.count - 1)))
                                            * CGFloat(component.value) / CGFloat(self.tokens.total)))
                        }
                    }
                    .clipShape(track)
                }
            }
            .dashboardMeter(self.skin)
        }
        .frame(height: 8)
    }
}

private struct TokenComponent: Identifiable {
    let id: String
    let value: Int64
    let color: Color
}

private struct TokenLegend: View {
    @Environment(\.tokenBarSkin) private var skin
    let label: String
    let value: Int64
    let costUsd: Double?
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 3)
                .fill(self.color)
                .frame(width: 6, height: 6)
            Text(self.label)
                .foregroundStyle(self.skin.secondary)
            Spacer(minLength: 4)
            Text(self.value.compactCount)
                .font(self.skin.dashboardMetric(10.5, weight: .regular, classicDesign: .default))
                .monospacedDigit()
            if let costText = self.costText {
                Text(costText)
                    .font(self.skin.dashboardMetric(10.5, weight: .regular, classicDesign: .default))
                    .foregroundStyle(self.skin.cost.opacity(0.76))
                    .monospacedDigit()
            } else {
                Text("—")
                    .foregroundStyle(self.skin.tertiary)
            }
        }
        .font(self.skin.body(10.5))
        .frame(maxWidth: .infinity)
        .lineLimit(1)
    }

    private var costText: String? {
        guard let costUsd = self.costUsd, costUsd.isFinite, costUsd >= 0 else { return nil }
        return costUsd.tokenComponentCostText
    }
}

private enum QuotaDayText {
    static func value(_ value: Double?, partial: Bool, adjusted: Bool, unknown: String = "—") -> String {
        guard let value else { return unknown }
        let prefix = adjusted ? "≈" : partial ? "≥" : ""
        return prefix + value.formatted(.number.precision(.fractionLength(0 ... 1))) + "%"
    }
}

private struct InlinePlaceholder: View {
    @Environment(\.tokenBarSkin) private var skin
    let text: String

    var body: some View {
        Text(self.text)
            .font(self.skin.body(10.5))
            .foregroundStyle(self.skin.secondary)
            .lineLimit(1)
    }
}

private enum TokenBarPalette {
    static let indigo = Color(red: 0.48, green: 0.41, blue: 0.86)
    static let blue = Color(red: 0.28, green: 0.58, blue: 0.88)
    static let mint = Color(red: 0.24, green: 0.69, blue: 0.59)
    static let orange = Color(red: 0.91, green: 0.57, blue: 0.25)
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

extension Int64 {
    var compactCount: String {
        let absolute = abs(Double(self))
        let divisor: Double
        let suffix: String
        switch absolute {
        case 1_000_000_000...:
            divisor = 1_000_000_000
            suffix = "B"
        case 1_000_000...:
            divisor = 1_000_000
            suffix = "M"
        case 1_000...:
            divisor = 1_000
            suffix = "K"
        default:
            return self.formatted()
        }
        return "\((Double(self) / divisor).formatted(.number.precision(.fractionLength(0 ... 1))))\(suffix)"
    }

    func saturatingAdd(_ other: Int64) -> Int64 {
        let (value, overflow) = self.addingReportingOverflow(other)
        guard overflow else { return value }
        return other >= 0 ? .max : .min
    }
}

extension Double {
    var usdText: String {
        String(
            format: "$%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            self)
    }

    func costText(tokenTotal: Int64) -> String {
        tokenTotal > 0 && self <= 0 ? "—" : self.usdText
    }

    fileprivate var tokenComponentCostText: String {
        self > 0 && self < 0.01 ? "<$0.01" : self.usdText
    }
}

extension String {
    func menuTruncated(to limit: Int) -> String {
        guard self.count > limit else { return self }
        return "\(self.prefix(max(0, limit - 1)))…"
    }

    var shortDateLabel: String {
        self.count >= 10 ? String(self.suffix(5)).replacingOccurrences(of: "-", with: "/") : self
    }
}

extension WeeklyQuotaDailyUsage {
    var menuValueText: String {
        self.usedPercentagePoints.formatted(
            .number.precision(.fractionLength(0 ... 1))) + "pp"
    }

    var menuHelpText: String {
        let base = "TokenBar 在 \(self.date) 各次采样之间观测到的每周额度变化。"
        guard self.isPartial else { return base }
        return base + "记录从额度周期中途开始，"
            + "仅覆盖开始记录后的当日用量。"
    }
}

extension Date {
    var compactQuotaTimeText: String {
        self.formatted(.dateTime.month(.twoDigits).day(.twoDigits)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    var compactPastText: String {
        let seconds = max(0, Int(Date().timeIntervalSince(self)))
        switch seconds {
        case 0 ..< 60:
            return "刚刚"
        case 60 ..< 3600:
            return "\(seconds / 60) 分钟前"
        case 3600 ..< 86_400:
            return "\(seconds / 3600) 小时前"
        default:
            return "\(seconds / 86_400) 天前"
        }
    }

    var compactFutureText: String {
        let seconds = max(0, Int(self.timeIntervalSinceNow))
        if seconds < 60 {
            return "1 分钟内"
        }
        if seconds < 3600 {
            return "\(seconds / 60) 分钟后"
        }
        if seconds < 86_400 {
            let hours = seconds / 3600
            let minutes = (seconds % 3600) / 60
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分钟后" : "\(hours) 小时后"
        }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        return hours > 0 ? "\(days) 天 \(hours) 小时后" : "\(days) 天后"
    }
}

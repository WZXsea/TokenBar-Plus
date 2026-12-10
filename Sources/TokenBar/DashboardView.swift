import Charts
import SwiftUI
import TokenBarCore

struct DashboardSummaryView: View {
    static let defaultSections: [TokenBarDashboardSection] = [.speed, .quota, .today, .weeklyReset, .activity]

    @Bindable var model: DashboardModel
    let showsClaude: Bool
    let showsGrok: Bool
    let showsAntigravity: Bool
    var showsZCode: Bool = false
    var showsWorkBuddy: Bool = false
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    var sections: [TokenBarDashboardSection] = DashboardSummaryView.defaultSections
    var onConnectWorkBuddy: (() -> Void)?

    static func preferredHeight(
        quota: QuotaSnapshot?,
        providesQuota: Bool = true,
        platform: TokenPlatform = .codex,
        showsClaude: Bool,
        showsGrok: Bool,
        showsAntigravity: Bool,
        showsZCode: Bool = false,
        showsWorkBuddy: Bool = false,
        sections: [TokenBarDashboardSection] = DashboardSummaryView.defaultSections) -> CGFloat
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
                        providesQuota: providesQuota, platform: platform))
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
            ForEach(Self.summarySections(
                self.sections,
                providesQuota: self.model.providesQuota(for: self.model.scope.platform),
                platform: self.model.scope.platform), id: \.self)
            { section in
                if section == .activity {
                    Divider().padding(.horizontal, 12).frame(height: 1)
                    ActivitySummarySection(
                        state: self.model.visibleActivity,
                        accentColor: self.accentColor,
                        showsChevron: false,
                        model: self.model,
                        platform: self.model.scope.platform)
                        .frame(height: ActivitySummarySection.preferredHeight)
                } else {
                    DashboardSectionContentView(
                        section: section,
                        model: self.model,
                        usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                        accentColor: self.accentColor,
                        showsWeeklyUsage: self.sections.contains(.quota) && self.sections.contains(.weeklyReset),
                        onConnectWorkBuddy: self.onConnectWorkBuddy)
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
}

/// The independently hosted, fixed-height summary sections used by the menu.
struct DashboardSectionContentView: View {
    let section: TokenBarDashboardSection
    @Bindable var model: DashboardModel
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    var showsResetCredits = true
    var showsWeeklyUsage = false
    var onConnectWorkBuddy: (() -> Void)?

    var quotaSettings: TokenBarSettings = .shared
    var quotaPresentation: QuotaMenuPresentation?

    static func preferredHeight(
        for section: TokenBarDashboardSection,
        quota: QuotaSnapshot?,
        showsResetCredits: Bool = true,
        showsWeeklyUsage: Bool = false,
        providesQuota: Bool = true,
        platform: TokenPlatform = .codex) -> CGFloat
    {
        switch section {
        case .speed: SpeedSummarySection.preferredHeight + 1
        case .quota where platform == .workbuddy:
            WorkBuddyCreditsSection.preferredHeight(for: quota?.accountCredits) + 1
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
                providesQuota: self.model.providesQuota(for: platform), platform: platform)
            VStack(spacing: 0) {
                Divider().padding(.horizontal, 12).frame(height: 1)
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
                accentColor: self.accentColor)
        case .quota where platform == .workbuddy:
            WorkBuddyCreditsSection(state: quotaState, accentColor: self.accentColor, onConnect: self.onConnectWorkBuddy)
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
    static let preferredHeight: CGFloat = 176
    let snapshot: ActivitySnapshot?
    let platform: TokenPlatform
    let accentColor: Color
    @State private var selectedScope: SpeedAgentScope = .main
    @State private var selectedModel: String? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["TOKENBAR_DEMO_SPEED_MODEL"]
        #else
        return nil
        #endif
    }()

    private var selection: SpeedModelPresentation {
        SpeedModelPresentation(snapshot: self.snapshot, platform: self.platform, scope: self.selectedScope, model: self.selectedModel)
    }

    var body: some View {
        let selection = self.selection
        let presentation = selection.summary
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(SpeedSummaryPresentation.title(for: self.platform)).font(.system(size: 12, weight: .semibold))
                Spacer()
                Picker("智能体", selection: self.$selectedScope) {
                    ForEach(SpeedAgentScope.allCases, id: \.self) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.mini)
                .labelsHidden()
                .frame(width: 112)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(presentation.latestSpeedValueText)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(presentation.latestSample == nil ? Color.secondary : self.accentColor)
                Text("tok/s").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                self.metric(self.selectedModel == nil ? "今日全体均速" : "样本均速",
                    value: self.selectedModel == nil ? presentation.todaySpeedText
                        : selection.sampleTokensPerSecond.map { SpeedSummaryPresentation.rateValueText($0) + " tok/s" } ?? "—")
                Spacer(minLength: 4)
                self.metric("首 token", value: presentation.latestFirstTokenText)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    self.modelButton(nil, label: "全部")
                    ForEach(selection.models, id: \.self) { model in
                        self.modelButton(model, label: model)
                    }
                }
            }
            .frame(height: 18)
            SpeedTrendChartView(points: selection.points, accentColor: self.accentColor)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
        .frame(height: Self.preferredHeight, alignment: .topLeading)
        .onChange(of: self.platform) { self.selectedModel = nil; self.selectedScope = .main }
        .onChange(of: self.selectedScope) { self.selectedModel = nil }
        .onChange(of: selection.models) { _, models in
            if let selectedModel = self.selectedModel, !models.contains(selectedModel) { self.selectedModel = nil }
        }
        .help(SpeedSummaryPresentation.helpText(for: self.platform))
    }

    private func modelButton(_ model: String?, label: String) -> some View {
        Button { self.selectedModel = model } label: {
            HStack(spacing: 3) {
                if let model {
                    Circle().fill(SpeedTrendChartView.modelColor(model: model, accentColor: self.accentColor))
                        .frame(width: 5, height: 5)
                }
                Text(label).font(.system(size: 9, weight: self.selectedModel == model ? .semibold : .regular))
            }
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(self.selectedModel == model ? self.accentColor.opacity(0.13) : Color.secondary.opacity(0.06),
                in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.map { "查看 \($0) 速率" } ?? "查看全部模型速率")
        .accessibilityAddTraits(self.selectedModel == model ? .isSelected : [])
    }

    private func metric(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 10.5, weight: .medium, design: .rounded))
                .monospacedDigit().lineLimit(1)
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

    static func showsDayLegend(for quota: QuotaSnapshot) -> Bool {
        guard let weekly = quota.weekly else { return false }
        return weekly.usageKnown && weekly.usedPercent.isFinite && weekly.usedPercent > 0
    }

    static func quotaHeight(quota: QuotaSnapshot?) -> CGFloat {
        let creditHeight = quota?.resetCredits == nil ? 0 : self.resetCreditsIncrement
        guard let quota, quota.weekly != nil || quota.session != nil else {
            return self.unavailableQuotaHeight + creditHeight
        }
        // Header, its spacing and the two vertical insets surround the fixed-size dial.
        return 36 + self.gaugeSize(for: quota) + (self.showsDayLegend(for: quota) ? 18 : 0) + creditHeight
    }
}

struct DashboardHeaderView: View {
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
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if self.model.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                }
                Image(systemName: "clock")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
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
    let selection: DashboardScope
    let scopes: [DashboardScope]
    let accentColor: Color
    let onSelect: (DashboardScope) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(self.scopes) { scope in
                Text(scope.displayName)
                    .font(.system(
                        size: 10.5,
                        weight: self.selection == scope ? .semibold : .medium))
                    .foregroundStyle(self.selection == scope ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background {
                        if self.selection == scope {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(self.accentColor.opacity(0.18))
                        }
                    }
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
        .background(Color.secondary.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("平台")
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

private struct QuotaPlanBadge: View {
    let presentation: QuotaPlanBadgePresentation

    var body: some View {
        Group {
            if self.presentation.style == .premium {
                HStack(spacing: 3) {
                    Image(systemName: "crown.fill")
                        .font(.system(size: 8, weight: .semibold))
                    Text(self.presentation.title)
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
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
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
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

private struct WorkBuddyCreditsSection: View {
    let state: DashboardSourceState<QuotaSnapshot>
    let accentColor: Color
    let onConnect: (() -> Void)?

    static func preferredHeight(for credits: WorkBuddyAccountCredits?) -> CGFloat {
        credits.map { 58 + CGFloat($0.groups.count) * 18 } ?? 48
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("积分余额")
                    .font(.system(size: 12, weight: .semibold))
                if let plan = QuotaPlanBadgePresentation(snapshot: self.state.value) {
                    QuotaPlanBadge(presentation: plan)
                        .frame(height: 14)
                }
                Spacer()
                if let error = self.state.errorMessage {
                    let needsLogin = error == WorkBuddyQuotaServiceError.authorizationRequired.localizedDescription
                    Text(needsLogin ? "待连接" : "刷新失败")
                        .font(.system(size: 10))
                        .foregroundStyle(needsLogin ? Color.secondary : .orange)
                        .help(error)
                } else if self.state.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                }
                if let onConnect = self.onConnect, !self.state.isRefreshing,
                   self.state.value?.accountCredits == nil || self.state.errorMessage != nil {
                    Button(action: onConnect) {
                        Label("连接 WorkBuddy 官网", systemImage: "arrow.up.right.square")
                            .font(.system(size: 10.5))
                            .foregroundStyle(self.accentColor)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if let snapshot = self.state.value, let credits = snapshot.accountCredits {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(self.points(credits.remaining))
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(self.accentColor)
                        .monospacedDigit()
                    Text("积分")
                    Spacer()
                    Text("\(self.state.errorMessage == nil ? "采样于" : "上次采样") \(snapshot.updatedAt.compactQuotaTimeText)")
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

                ForEach(credits.groups.indices, id: \.self) { index in
                    let group = credits.groups[index]
                    HStack(spacing: 6) {
                        Text(group.name)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let expiry = group.expiresAt {
                            Text([group.dateLabel, expiry.compactQuotaTimeText].compactMap { $0 }.joined(separator: " "))
                                .foregroundStyle(.secondary)
                                .help(expiry.formatted(date: .long, time: .shortened))
                        }
                        Text("\(self.points(group.remaining)) 积分")
                            .monospacedDigit()
                    }
                    .font(.system(size: 10.5))
                    .frame(height: 13)
                }
            } else {
                InlinePlaceholder(text: self.state.isRefreshing ? "正在获取积分余额…" : "积分快照待获取")
                    .help(self.state.errorMessage ?? "积分余额待获取")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    private func points(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

private struct QuotaSummarySection: View {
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
                    .font(.system(size: 12, weight: .semibold))
                if let plan = QuotaPlanBadgePresentation(snapshot: self.state.value) {
                    QuotaPlanBadge(presentation: plan)
                        .frame(height: 14)
                }
                Spacer()
                if self.platform == .antigravity, let error = self.state.errorMessage {
                    HStack(spacing: 4) {
                        if let sample = self.state.value {
                            Text("上次采样 \(sample.updatedAt.compactQuotaTimeText)")
                                .foregroundStyle(.secondary)
                        }
                        Text("刷新失败").foregroundStyle(.orange)
                    }
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .help(error)
                } else if let snapshot = self.state.value, snapshot.origin == .antigravityCLI {
                    Text("CLI · \(snapshot.updatedAt.compactQuotaTimeText)")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .help(self.sampleText(snapshot))
                } else if self.state.errorMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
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
                        Text("重置以来").foregroundStyle(.secondary)
                        Spacer()
                        if let totals = self.validWeeklyUsage?.totals {
                            Text("\(totals.tokens.total.compactCount) token")
                                .fontWeight(.medium).monospacedDigit()
                            Text(totals.costUsd.costText(tokenTotal: totals.tokens.total))
                                .foregroundStyle(TokenBarVisualStyle.costAccentColor)
                        }
                    }
                    if let totals = self.validWeeklyUsage?.totals {
                        Text("\(totals.sessionCount) 个会话 · \(totals.requestCount) 轮")
                            .foregroundStyle(.secondary)
                    } else {
                        InlinePlaceholder(text: "重置后的用量待获取")
                    }
                }
                .font(.system(size: 10.5))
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
    let snapshot: QuotaResetCreditsSnapshot

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "arrow.counterclockwise.circle")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("额外重置")
                .font(.system(size: 11.5, weight: .medium))
            Spacer()
            Text(self.countText)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if let expiration = self.snapshot.nextExpiresAt {
                Text("· \(expiration.compactFutureText)到期")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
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
                .font(.system(size: 13, weight: .semibold))
            Text(ResetCreditsDetailPresentation.countText(self.snapshot))
                .font(.system(size: 11, weight: .medium))
            if Self.showsServerCount(self.snapshot), let count = self.snapshot.serverAvailableCount {
                Text("服务端标记可用 \(count) 次；上方为采样时仍有效的次数。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .frame(height: Self.preferredHeight(for: self.snapshot), alignment: .center)
    }
}

struct ResetCreditDetailEntryView: View {
    static let preferredHeight: CGFloat = 48
    let credit: QuotaResetCredit
    let index: Int
    let sampledAt: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ResetCreditsDetailPresentation.title(for: self.credit, index: self.index, sampledAt: self.sampledAt))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(self.credit.isAvailable(at: self.sampledAt) ? Color.green : Color.primary)
                .lineLimit(1)
            Text(ResetCreditsDetailPresentation.expirationText(for: self.credit))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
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
    static let preferredHeight: CGFloat = 48
    let snapshot: QuotaResetCreditsSnapshot

    var body: some View {
        Text(ResetCreditsDetailPresentation.emptyText(self.snapshot))
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .frame(height: Self.preferredHeight)
    }
}

struct ResetCreditsDetailFooterView: View {
    static let preferredHeight: CGFloat = 28
    let sampledAt: Date

    var body: some View {
        Text("本次返回的全部记录 · 采样：\(ResetCreditsDetailPresentation.timestampText(self.sampledAt))")
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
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
            Divider().frame(height: 1)
            if self.snapshot.credits.isEmpty {
                ResetCreditsDetailEmptyView(snapshot: self.snapshot)
            } else {
                ForEach(Array(self.snapshot.credits.enumerated()), id: \.offset) { index, credit in
                    ResetCreditDetailEntryView(credit: credit, index: index, sampledAt: self.sampledAt)
                }
            }
            Divider().frame(height: 1)
            ResetCreditsDetailFooterView(sampledAt: self.sampledAt)
        }
        .frame(width: Self.preferredWidth, height: Self.preferredHeight(for: self.snapshot))
    }
}

private struct WeeklyResetActivitySection: View {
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
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let totals = self.summary?.totals {
                    Text(totals.tokens.total.compactCount)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("token")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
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
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TokenBarVisualStyle.costAccentColor)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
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
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(totals.tokens.total.compactCount)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("token")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    Text(totals.costUsd.costText(tokenTotal: totals.tokens.total))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TokenBarVisualStyle.costAccentColor)
                }

                if self.showsQuotaUsage {
                    HStack(spacing: 4) {
                        Text(self.weeklyQuotaUsage == nil && self.dayBreakdown?.wasAdjustedForQuotaCorrection == true ? "今日估算周额度" : "今日已用周额度")
                            .foregroundStyle(.secondary)
                        Text(QuotaDayText.value(self.weeklyQuotaUsage?.usedPercentagePoints ?? self.dayBreakdown?.todayUsedPercentagePoints,
                            partial: self.weeklyQuotaUsage?.isPartial ?? self.dayBreakdown?.todayIsPartial ?? false,
                            adjusted: self.weeklyQuotaUsage == nil && self.dayBreakdown?.wasAdjustedForQuotaCorrection == true,
                            unknown: "待记录"))
                            .fontWeight(.medium).foregroundStyle(self.accentColor).monospacedDigit()
                        Spacer()
                    }
                    .font(.system(size: 10))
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
                        .font(.system(size: 12, weight: .semibold))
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
    let usage: WeeklyQuotaDailyUsage
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    var leadingSeparator = false

    var body: some View {
        HStack(spacing: 3) {
            Text(self.leadingSeparator ? "· 每周额度" : "每周额度")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            Text(self.usage.menuValueText)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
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
        case ..<0.85: TokenBarPalette.mint
        case ..<1.25: self.accentColor
        case ..<2: Color.orange
        default: Color.red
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
                    color: self.accentColor)
                TokenLegend(
                    label: "输出",
                    value: self.totals.tokens.output,
                    costUsd: self.totals.tokenCosts?.output,
                    color: TokenBarPalette.blue)
            }
            HStack(spacing: 16) {
                TokenLegend(
                    label: self.showsCachePercentage ? "缓存 \(self.totals.tokens.cachePercentageText)" : "缓存",
                    value: self.totals.tokens.displayedCache,
                    costUsd: self.totals.tokenCosts?.displayedCache,
                    color: TokenBarPalette.mint)
                    .help("命中率为缓存读取量占全部输入 token 的比例。")
                TokenLegend(
                    label: "推理",
                    value: self.totals.tokens.reasoning,
                    costUsd: self.totals.tokenCosts?.reasoning,
                    color: TokenBarPalette.orange)
            }

            if self.showsMetadata || self.showsTotalCost {
            HStack {
                if self.showsMetadata {
                    Text(self.metadataText)
                }
                Spacer()
                if self.showsTotalCost {
                    Text(self.totals.costUsd.costText(tokenTotal: self.totals.tokens.total))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(TokenBarVisualStyle.costAccentColor)
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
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
    let tokens: TokenBreakdown
    let accentColor: Color

    private var components: [TokenComponent] {
        [
            TokenComponent(id: "input", value: self.tokens.displayedInput, color: self.accentColor),
            TokenComponent(id: "output", value: self.tokens.output, color: TokenBarPalette.blue),
            TokenComponent(
                id: "cache",
                value: self.tokens.displayedCache,
                color: TokenBarPalette.mint),
            TokenComponent(id: "reasoning", value: self.tokens.reasoning, color: TokenBarPalette.orange),
        ].filter { $0.value > 0 }
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.16))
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
                    .clipShape(Capsule())
                }
            }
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
    let label: String
    let value: Int64
    let costUsd: Double?
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(self.color)
                .frame(width: 6, height: 6)
            Text(self.label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(self.value.compactCount)
                .monospacedDigit()
            if let costText = self.costText {
                Text(costText)
                    .fontWeight(.regular)
                    .foregroundStyle(TokenBarVisualStyle.costAccentColor.opacity(0.76))
                    .monospacedDigit()
            } else {
                Text("—")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 10.5))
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
    let text: String

    var body: some View {
        Text(self.text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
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

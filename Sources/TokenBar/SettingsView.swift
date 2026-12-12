import AppKit
import SwiftUI
import TokenBarCore

struct TokenBarSettingsView: View {
    @Bindable var settings: TokenBarSettings
    let softwareUpdates: SoftwareUpdateController?
    @Bindable var loginItem: LoginItemController
    let memoryTelemetry: MemoryTelemetryController?
    let activitySync: ActivitySyncController?
    let syncNow: () -> Void
    let testResetAnimation: () -> Void
    let pricingStore: ModelPricingStore
    let priceQuoteService: (any ModelPriceQuoting)?
    let observedPricingModels: [ObservedPricingModel]
    let onReturnToApp: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var selectedPage: SettingsPage
    @State private var searchText = ""
    @State private var showsAppearancePreferences = false
    @State private var showsModelPricing = false

    init(
        settings: TokenBarSettings,
        softwareUpdates: SoftwareUpdateController? = nil,
        loginItem: LoginItemController = .shared,
        memoryTelemetry: MemoryTelemetryController? = nil,
        activitySync: ActivitySyncController? = nil,
        syncNow: @escaping () -> Void = {},
        testResetAnimation: @escaping () -> Void = {},
        pricingStore: ModelPricingStore = .shared,
        priceQuoteService: (any ModelPriceQuoting)? = nil,
        observedPricingModels: [ObservedPricingModel] = [],
        initialPage: SettingsPage = .general,
        onReturnToApp: (() -> Void)? = nil)
    {
        self.settings = settings
        self.softwareUpdates = softwareUpdates
        self.loginItem = loginItem
        self.memoryTelemetry = memoryTelemetry
        self.activitySync = activitySync
        self.syncNow = syncNow
        self.testResetAnimation = testResetAnimation
        self.pricingStore = pricingStore
        self.priceQuoteService = priceQuoteService
        self.observedPricingModels = observedPricingModels
        self.onReturnToApp = onReturnToApp
        self._selectedPage = State(initialValue: initialPage)
    }

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                self.sidebar
                    .frame(width: min(212, max(170, geometry.size.width * 0.25)))
                Divider()
                self.detail
            }
            .sheet(isPresented: self.$showsModelPricing) {
                ModelPricingSettingsView(
                    store: self.pricingStore,
                    quoteService: self.priceQuoteService,
                    observedModels: self.observedPricingModels,
                    preferredSize: CGSize(
                        width: min(620, geometry.size.width - 32),
                        height: min(660, geometry.size.height - 32)))
            }
        }
        .frame(minWidth: 610, idealWidth: 860, minHeight: 426, idealHeight: 650)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            self.loginItem.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification))
        { _ in
            self.loginItem.refresh()
        }
    }

    private var detail: some View {
        ZStack {
            self.detailPage
                .id(self.selectedPage)
                .transition(self.reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 7)),
                    removal: .opacity))
        }
        .clipped()
    }

    private var detailPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(self.selectedPage.title)
                        .font(.system(size: 28))
                        .accessibilityAddTraits(.isHeader)
                    Text(self.selectedPage.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 19) {
                    self.pageContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .tint(.accentColor)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 30)
            .padding(.top, 27)
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity)
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                NSApp.keyWindow?.performClose(nil)
                self.onReturnToApp?()
            } label: {
                Label("返回应用", systemImage: "chevron.left")
                    .font(.callout)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.top, 13)

            self.searchField
                .padding(.horizontal, 15)
                .padding(.top, 9)
                .padding(.bottom, 11)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let matches = self.visiblePages
                    if matches.isEmpty {
                        Text("未找到匹配的设置")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(7)
                    }

                    ForEach(SettingsPage.Group.allCases) { group in
                        let pages = matches.filter { $0.group == group }
                        if !pages.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 8)
                                    .padding(.bottom, 3)
                                    .accessibilityAddTraits(.isHeader)

                                ForEach(pages) { page in
                                    SettingsNavigationRow(page: page, selected: self.selectedPage == page) {
                                        self.navigate(to: page)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
            }

            Spacer(minLength: 0)
        }
        .padding(.bottom, 12)
        .background(Color.primary.opacity(0.04))
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("搜索设置", text: self.$searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused(self.$searchFocused)
                .onSubmit {
                    if let firstMatch = self.visiblePages.first,
                       !self.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        self.navigate(to: firstMatch)
                    }
                }
                .onExitCommand {
                    self.searchText = ""
                    self.searchFocused = false
                }

            if !self.searchText.isEmpty {
                Button("清空搜索", systemImage: "xmark.circle.fill") {
                    self.searchText = ""
                    self.searchFocused = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(
                    self.searchFocused ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.09),
                    lineWidth: 1)
                .allowsHitTesting(false)
        }
        .background {
            Button("搜索设置") {
                self.searchFocused = true
            }
            .keyboardShortcut("f", modifiers: .command)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var visiblePages: [SettingsPage] {
        SettingsPage.allCases.filter { page in
            switch page {
            case .sync where self.activitySync == nil, .memory where self.memoryTelemetry == nil: false
            default: page.matches(self.searchText)
            }
        }
    }

    private func navigate(to page: SettingsPage) {
        if page == .appearance, !self.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.showsAppearancePreferences = SettingsPage.searchesAppearanceOptions(self.searchText)
        }
        self.searchText = ""
        self.searchFocused = false
        withAnimation(self.reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            self.selectedPage = page
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch self.selectedPage {
        case .general:
            self.generalSettings
        case .appearance:
            AppearanceSettingsView(
                settings: self.settings,
                showsPreferences: self.$showsAppearancePreferences)
        case .platforms:
            self.platformSettings
        case .menuBar:
            self.menuBarSettings
        case .dashboard:
            self.dashboardLayoutSection
        case .quota:
            self.quotaSettings
        case .records:
            self.recordSettings
        case .pricing:
            self.pricingSettings
        case .sync:
            if let sync = self.activitySync {
                self.syncSettings(sync)
            }
        case .memory:
            if let memory = self.memoryTelemetry {
                self.memorySettings(memory)
            }
        }
    }

    @ViewBuilder
    private var generalSettings: some View {
        SettingsSection("启动") {
            SettingsToggle(
                "登录时启动 TokenBar",
                isOn: Binding(
                    get: { self.loginItem.isEnabled },
                    set: { self.loginItem.setEnabled($0) }))
                .disabled(!self.loginItem.isAvailable)

            Text(self.loginItem.detail)
                .font(.caption)
                .foregroundStyle(.secondary)

            if self.loginItem.requiresApproval {
                Button("打开登录项设置") {
                    self.loginItem.openSystemSettings()
                }
            }

            if let errorMessage = self.loginItem.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }

        if let updates = self.softwareUpdates {
            @Bindable var updates = updates
            SettingsSection("软件更新") {
                SettingsToggle("自动检查新版本", isOn: $updates.automaticallyChecks)
                HStack {
                    Text("当前版本 " + updates.installedTag)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(updates.isChecking ? "正在检查…" : "检查更新") { updates.checkNow() }
                        .disabled(updates.isChecking)
                }
                if let status = updates.statusText {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }

        SettingsSection("数据刷新") {
            SettingsPicker("后台刷新间隔", selection: self.$settings.refreshInterval) {
                ForEach(TokenBarRefreshInterval.allCases) { interval in
                    Text(interval.displayName).tag(interval)
                }
            }

            SettingsHelp(
                "会话活跃时，每轮刷新结束后等待所选间隔。会话空闲 60 秒后，刷新间隔至少为 5 分钟。检测到新记录时立即恢复所选间隔。额度的自动查询间隔至少为 60 秒。")
        }

        SettingsSection("默认设置") {
            SettingsRow("应用偏好") {
                Button("恢复默认设置") {
                    self.settings.resetToDefaults()
                    self.softwareUpdates?.automaticallyChecks = true
                    self.loginItem.setEnabled(false)
                }
            }
        }
    }

    private var platformSettings: some View {
        SettingsSection() {
            SettingsToggle("显示 Claude Code", isOn: self.$settings.showsClaude)
            SettingsToggle("显示 Grok Build", isOn: self.$settings.showsGrok)
            SettingsToggle("显示 Antigravity", isOn: self.$settings.showsAntigravity)
            SettingsToggle("显示 ZCode", isOn: self.$settings.showsZCode)
            SettingsToggle("显示 WorkBuddy", isOn: self.$settings.showsWorkBuddy)
            if self.settings.showsWorkBuddy {
                Button("连接 WorkBuddy 官网…") {
                    WorkBuddyAccountConnection.shared.showLogin()
                }
            }

            Text("更改立即生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var menuBarSettings: some View {
        SettingsSection("指标与速率") {
            SettingsPicker("上行", selection: self.$settings.statusBarTopMetric) {
                ForEach(TokenBarStatusMetric.allCases) { metric in
                    Text(metric.displayName).tag(metric)
                }
            }

            SettingsPicker("下行", selection: self.$settings.statusBarBottomMetric) {
                ForEach(TokenBarStatusMetric.allCases) { metric in
                    Text(metric.displayName).tag(metric)
                }
            }

            SettingsToggle("显示速率折线图", isOn: self.$settings.showsStatusBarSpeedChart)

            Text("折线图展示最近最多 30 轮有效速率样本。WorkBuddy 在额度行显示可用积分。上下行均可选择隐藏。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var quotaSettings: some View {
        SettingsSection("进度与表盘") {
            SettingsToggle(
                "按工作日计算每周使用进度",
                isOn: self.$settings.usesWeekdayWeeklyPacing)

            Text("将每周使用进度分配至五个工作日。周六和周日维持预期用量。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SettingsPicker("表盘指针", selection: self.$settings.quotaGaugePointer) {
                ForEach(QuotaGaugePointer.allCases) { pointer in
                    Text(pointer.displayName).tag(pointer)
                }
            }

            SettingsPicker("指针位置", selection: self.$settings.quotaGaugeMount) {
                ForEach(QuotaGaugeMount.allCases) { mount in
                    Text(mount.displayName).tag(mount)
                }
            }

            SettingsPicker("表盘线条", selection: self.$settings.quotaGaugeOutline) {
                ForEach(QuotaGaugeOutline.allCases) { outline in
                    Text(outline.displayName).tag(outline)
                }
            }
        }

        SettingsSection("庆祝动画") {
            SettingsRow("额度重置时显示彩纸") {
                HStack(spacing: 8) {
                    Picker("额度重置时显示彩纸", selection: self.$settings.resetCelebration) {
                        ForEach(TokenBarResetCelebration.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .labelsHidden()

                    Button("测试动画") {
                        self.testResetAnimation()
                    }
                }
            }

            Text("从平台对应的菜单栏区域播放动画，鼠标点击可穿透动画。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var recordSettings: some View {
        SettingsSection("统计与会话") {
            SettingsPicker("统计时区", selection: self.$settings.statisticsTimeZone) {
                ForEach(TokenBarStatisticsTimeZone.allCases) { timeZone in
                    Text(timeZone.displayName).tag(timeZone)
                }
            }

            Text("使用 UTC 可使今日及每日总量与 Codex 用量仪表盘保持一致。")
                .font(.caption)
                .foregroundStyle(.secondary)

            SettingsPicker("主菜单最近会话上限", selection: self.$settings.recentSessionCount) {
                ForEach(TokenBarRecentSessionCount.allCases) { count in
                    Text("\(count.rawValue)").tag(count)
                }
            }

            SettingsToggle(
                "悬停时显示完整请求内容",
                isOn: self.$settings.showsFullRequestContentOnHover)
        }
    }

    private var pricingSettings: some View {
        SettingsSection("计价规则") {
            Text("自动价格来源：官方价格表、OpenRouter、内置备用价。已启用的自定义规则优先使用。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("管理模型单价…") {
                self.showsModelPricing = true
            }
        }
    }

    private func syncSettings(_ activitySync: ActivitySyncController) -> some View {
        SettingsSection("服务器与设备") {
            SettingsToggle("跨设备同步使用记录", isOn: self.$settings.syncEnabled)

            SettingsRow("服务器 URL") {
                TextField(
                    "服务器 URL",
                    text: self.$settings.syncServerURL,
                    prompt: Text("https://sync.example.com"))
                    .labelsHidden()
                    .frame(maxWidth: 230)
            }

            SettingsRow("设备访问令牌") {
                SecureField(
                    "设备访问令牌",
                    text: Binding(
                        get: { activitySync.token },
                        set: { activitySync.token = $0 }))
                    .labelsHidden()
                    .frame(maxWidth: 230)
            }

            SettingsRow("设备名称") {
                TextField("设备名称", text: self.$settings.syncDeviceName)
                    .labelsHidden()
                    .frame(maxWidth: 230)
            }

            SettingsRow("设备 ID") {
                Text(self.settings.syncDeviceID)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel("设备 ID，\(self.settings.syncDeviceID)")
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(self.syncStatusColor(
                        self.syncDisplayPhase(activitySync.report)))
                    .frame(width: 7, height: 7)
                Text(self.syncStatusTitle(activitySync.report))
                Spacer()
                Button("立即同步") {
                    self.syncNow()
                }
                .disabled(
                    !self.settings.syncEnabled
                        || activitySync.report.phase == .syncing)
            }

            if self.settings.syncEnabled,
               let message = activitySync.credentialMessage
                ?? activitySync.configurationMessage
                ?? activitySync.report.message,
               !message.isEmpty
            {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(
                        activitySync.report.phase == .success
                            ? Color.secondary
                            : Color.red)
            }

            VStack(alignment: .leading, spacing: 5) {
                SettingsHelp("同步会话名称、ID、Token 数量、模型及时间，便于查找和复制会话。")
                SettingsHelp(
                    "传输前会移除提示词与输出正文、工作区详情、绝对路径及平台凭据。同步出错时保留本地使用记录。")
            }
        }
    }

    private func memorySettings(_ memoryTelemetry: MemoryTelemetryController) -> some View {
        SettingsSection("监测与本地配置") {
            SettingsToggle(
                "监测 Codex 记忆用量",
                isOn: self.$settings.monitorsCodexMemory)

            SettingsHelp(
                "关闭监测会停止接收器、隐藏记忆用量，并从多设备同步中移除记忆用量数据。Codex 的记忆功能仍按 Codex 自身的设置运行。")

            if self.settings.monitorsCodexMemory {
                SettingsRow("接收器") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(memoryTelemetry.receiverState.isListening ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(memoryTelemetry.receiverState.title)
                            .accessibilityLabel("接收器，\(memoryTelemetry.receiverState.title)")
                    }
                }

                Text(memoryTelemetry.receiverState.detail ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                SettingsRow("Codex 配置") {
                    Text(memoryTelemetry.configurationState.title)
                        .accessibilityLabel("Codex 配置，\(memoryTelemetry.configurationState.title)")
                }

                Text(memoryTelemetry.configurationState.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if memoryTelemetry.configurationState.canInstall {
                    Button(
                        memoryTelemetry.configurationState == .needsAnalytics
                            ? "启用 Codex 分析"
                            : "启用记忆指标")
                    {
                        memoryTelemetry.installConfiguration()
                    }
                }

                if let message = memoryTelemetry.configurationErrorMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                SettingsHelp(
                    "启用后请重启 Codex 或 ChatGPT。Codex 在进程启动时加载设置，日志、调用追踪和提示词正文仍处于关闭状态。")
            }
        }
    }

    private var dashboardLayoutSection: some View {
        SettingsSection("板块顺序") {
            Text("选择板块与顺序。重置以来的统计随额度合并显示。")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(Array(self.settings.dashboardSectionOrder.enumerated()), id: \.element) { index, section in
                self.dashboardLayoutRow(section, at: index)
            }

            SettingsHelp("启用记忆监测后，可在 Codex 的仪表盘显示记忆板块。显示偏好与采集设置分别保存。")
        }
    }

    private func dashboardLayoutRow(_ section: TokenBarDashboardSection, at index: Int) -> some View {
        HStack(spacing: 10) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .trailing)
                .accessibilityHidden(true)

            Toggle(
                section.displayName,
                isOn: Binding(
                    get: { self.settings.isDashboardSectionVisible(section) },
                    set: { self.settings.setDashboardSection(section, isVisible: $0) }))
                .toggleStyle(.checkbox)
                .accessibilityLabel("显示\(section.displayName)")
                .accessibilityHint("排列第 \(index + 1) 位；按空格键切换显示状态")

            Spacer(minLength: 8)

            Button("上移\(section.displayName)", systemImage: "arrow.up") {
                self.settings.moveDashboardSection(section, by: -1)
            }
            .labelStyle(.iconOnly)
            .help("上移\(section.displayName)")
            .accessibilityHint("按空格键向上移动一位")
            .disabled(index == 0)

            Button("下移\(section.displayName)", systemImage: "arrow.down") {
                self.settings.moveDashboardSection(section, by: 1)
            }
            .labelStyle(.iconOnly)
            .help("下移\(section.displayName)")
            .accessibilityHint("按空格键向下移动一位")
            .disabled(index == self.settings.dashboardSectionOrder.count - 1)
        }
    }

    private func syncStatusTitle(_ report: ActivitySyncReport) -> String {
        switch self.syncDisplayPhase(report) {
        case .disabled:
            "已关闭"
        case .ready:
            "就绪"
        case .syncing:
            "正在同步…"
        case .success:
            "已同步 \(report.deviceCount) 台设备"
        case .partial:
            "部分同步完成"
        case .failure:
            "同步出错"
        }
    }

    private func syncDisplayPhase(_ report: ActivitySyncReport) -> ActivitySyncPhase {
        guard self.settings.syncEnabled else { return .disabled }
        return report.phase == .disabled ? .ready : report.phase
    }

    private func syncStatusColor(_ phase: ActivitySyncPhase) -> Color {
        switch phase {
        case .success: .green
        case .syncing: .blue
        case .partial, .failure: .orange
        case .disabled, .ready: .secondary
        }
    }
}

extension TokenBarTheme {
    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: .blue
        case .purple: .purple
        case .green: .green
        case .orange: .orange
        case .pink: .pink
        }
    }
}

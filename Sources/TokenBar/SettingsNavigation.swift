import SwiftUI
import TokenBarCore

enum SettingsPage: CaseIterable, Identifiable {
    case general, appearance
    case platforms, menuBar, dashboard, quota
    case records, pricing, sync, memory

    enum Group: String, CaseIterable, Identifiable {
        case app = "应用"
        case dashboard = "仪表盘"
        case data = "数据与同步"

        var id: Self { self }
    }

    var id: Self { self }

    var group: Group {
        switch self {
        case .general, .appearance: .app
        case .platforms, .menuBar, .dashboard, .quota: .dashboard
        case .records, .pricing, .sync, .memory: .data
        }
    }

    var title: String {
        switch self {
        case .general: "通用"
        case .appearance: "外观"
        case .platforms: "平台"
        case .menuBar: "菜单栏"
        case .dashboard: "菜单布局"
        case .quota: "额度"
        case .records: "使用记录"
        case .pricing: "模型价格"
        case .sync: "多设备同步"
        case .memory: "Codex 记忆"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .platforms: "square.stack"
        case .menuBar: "menubar.rectangle"
        case .dashboard: "rectangle.split.2x1"
        case .quota: "gauge.with.dots.needle.50percent"
        case .records: "clock.arrow.circlepath"
        case .pricing: "tag"
        case .sync: "arrow.triangle.2.circlepath"
        case .memory: "memorychip"
        }
    }

    var summary: String {
        switch self {
        case .general: "管理登录启动、软件更新和后台刷新。"
        case .appearance: "选择仪表盘皮肤，更改会立即生效。"
        case .platforms: "选择在菜单栏和仪表盘显示的平台。"
        case .menuBar: "选择菜单栏的两行指标及速率折线。"
        case .dashboard: "选择仪表盘显示的板块，调整排列顺序。"
        case .quota: "调整使用进度、表盘样式和额度重置动画。"
        case .records: "设置统计时区、最近会话和请求预览。"
        case .pricing: "管理用于计算 Token 费用的模型单价。"
        case .sync: "连接同步服务器，查看当前设备的同步状态。"
        case .memory: "查看本地接收状态，配置 Codex 记忆用量监测。"
        }
    }

    private static let appearanceOptions = [
        "外观偏好", "跟随系统明暗模式", "浅色模式主题", "深色模式主题", "显示背景纹理", "使用紧凑布局",
        "玻璃背景不透明度", "经典主题颜色", "强调色", "恢复默认外观",
    ]

    private static let skinNames = TokenBarSkinID.allCases.flatMap { [$0.displayName, $0.englishName] }

    static func searchesAppearanceOptions(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).contains { word in
            let keyword = String(word)
            return keyword.count > 1
                && self.appearanceOptions.contains { $0.localizedStandardContains(keyword) }
                && !self.skinNames.contains { $0.localizedStandardContains(keyword) }
        }
    }

    private var searchTerms: [String] {
        switch self {
        case .general: ["登录时启动 TokenBar", "打开登录项设置", "开机", "软件更新", "自动检查新版本", "检查更新",
                        "当前版本", "数据刷新", "后台刷新间隔", "应用偏好", "恢复默认设置"]
        case .appearance:
            Self.appearanceOptions + Self.skinNames
        case .platforms: ["显示 Claude Code", "显示 Grok Build", "显示 Antigravity", "显示 ZCode", "显示 WorkBuddy",
                          "连接 WorkBuddy 官网…", "连接官网"]
        case .menuBar: ["菜单栏显示", "指标与速率", "上行", "下行", "显示速率折线图", "隐藏", "可用积分"]
        case .dashboard: ["菜单板块", "板块顺序", "模块", "排序", "上移", "下移", "显示与隐藏"]
            + TokenBarDashboardSection.allCases.map(\.displayName)
        case .quota: ["按工作日计算每周使用进度", "进度与表盘", "表盘指针", "指针位置", "表盘线条", "庆祝动画",
                      "额度重置时显示彩纸", "测试动画"]
        case .records: ["统计与会话", "统计时区", "UTC", "本地时间", "主菜单最近会话上限", "悬停时显示完整请求内容"]
        case .pricing: ["费用", "计价规则", "管理模型单价…", "OpenRouter", "自定义规则", "恢复自动价格"]
        case .sync: ["跨设备同步使用记录", "服务器 URL", "设备访问令牌", "设备名称", "设备 ID", "立即同步"]
        case .memory: ["监测与本地配置", "监测 Codex 记忆用量", "接收器", "Codex 配置", "启用分析", "启用 Codex 分析", "启用记忆指标"]
        }
    }

    func matches(_ query: String) -> Bool {
        let terms = [self.title, self.summary] + self.searchTerms
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            terms.contains { $0.localizedStandardContains(String(word)) }
        }
    }
}

struct SettingsNavigationRow: View {
    let page: SettingsPage
    let selected: Bool
    let navigate: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: self.navigate) {
            HStack(spacing: 8) {
                Image(systemName: self.page.systemImage)
                    .font(.system(size: 12))
                    .frame(width: 17)
                    .foregroundStyle(self.selected ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                Text(self.page.title)
                    .font(.callout)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(self.background, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { self.hovered = $0 }
        .accessibilityAddTraits(self.selected ? .isSelected : [])
    }

    private var background: Color {
        if self.selected { return Color.accentColor.opacity(0.15) }
        return self.hovered ? Color.primary.opacity(0.07) : .clear
    }
}

struct SettingsSection<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.callout)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: 12) {
                self.content
            }
            .textFieldStyle(.roundedBorder)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.075))
                    .allowsHitTesting(false)
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(self.title)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityHidden(true)
            Spacer(minLength: 0)
            self.content
        }
    }
}

struct SettingsHelp: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(self.text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SettingsToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        self._isOn = isOn
    }

    var body: some View {
        SettingsRow(self.title) {
            Toggle(self.title, isOn: self.$isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .fixedSize()
        }
    }
}

struct SettingsPicker<Selection: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Selection
    let content: Content

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder content: () -> Content) {
        self.title = title
        self._selection = selection
        self.content = content()
    }

    var body: some View {
        SettingsRow(self.title) {
            Picker(self.title, selection: self.$selection) {
                self.content
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

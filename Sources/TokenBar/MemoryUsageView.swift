import Charts
import SwiftUI
import TokenBarCore

struct MemorySummarySection: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 114

    let usage: MemoryUsageSnapshot?
    let receiverState: MemoryReceiverState
    let configurationState: CodexMemoryConfigurationState
    let accentColor: Color

    private var totals: MemoryUsageTotals {
        self.usage?.today ?? .zero
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text("Codex 记忆")
                    .font(self.skin.title(12))
                    .skinSectionTitle()
                Text("今日")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
                Spacer()
                Text(self.totals.total.compactCount)
                    .font(self.skin.dashboardMetric(13))
                    .monospacedDigit()
                Text("token")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
                Image(systemName: "chevron.right")
                    .font(self.skin.body(9, weight: .semibold))
                    .foregroundStyle(self.skin.tertiary)
            }

            HStack(spacing: 8) {
                self.phaseSummary("阶段 1", usage: self.totals.phase1,
                    color: self.skin.isClassic ? self.accentColor : self.skin.input)
                self.phaseSummary("阶段 2", usage: self.totals.phase2,
                    color: self.skin.isClassic ? Color.blue : self.skin.output)
            }

            let combined = self.totals.combined
            HStack(spacing: 10) {
                self.inlineMetric("输入", combined.input)
                self.inlineMetric("缓存", combined.cachedInput)
                self.inlineMetric("输出", combined.output)
                self.inlineMetric("推理", combined.reasoningOutput)
            }

            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 3)
                    .fill(self.statusColor)
                    .frame(width: 6, height: 6)
                Text(self.statusText)
                    .lineLimit(1)
                Spacer()
                Text("费用 —")
                    .foregroundStyle(self.skin.tertiary)
            }
            .font(self.skin.body(9.5))
            .foregroundStyle(self.skin.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func phaseSummary(
        _ label: String,
        usage: MemoryPhaseUsage,
        color: Color) -> some View
    {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 1.5)
                .fill(color.opacity(0.78))
                .frame(width: 3, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(self.skin.body(9.5))
                    .foregroundStyle(self.skin.secondary)
                Text(usage.total.compactCount)
                    .font(self.skin.dashboardMetric(11.5))
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .dashboardInset(self.skin, radius: 6)
    }

    private func inlineMetric(_ label: String, _ value: Int64) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(self.skin.secondary)
            Text(value.compactCount)
                .font(self.skin.dashboardMetric(9.5, weight: .regular, classicDesign: .default))
                .monospacedDigit()
        }
        .font(self.skin.body(9.5))
    }

    private var statusText: String {
        guard self.receiverState.isListening else {
            return "接收器：\(self.receiverState.title.lowercased())"
        }
        guard self.configurationState == .configured else {
            return "Codex 配置：\(self.configurationState.title.lowercased())"
        }
        guard self.usage?.lastReceivedAt != nil else {
            return "等待 OTLP · 请重启 Codex/ChatGPT"
        }
        if let lastMemoryReceivedAt = self.usage?.lastMemoryReceivedAt {
            return "记忆指标上报于\(lastMemoryReceivedAt.memoryRelativeText)"
        }
        return "已连接 · 等待记忆运行"
    }

    private var statusColor: Color {
        let waiting = !self.receiverState.isListening || self.configurationState != .configured
            || self.usage?.lastReceivedAt == nil
        return waiting ? (self.skin.isClassic ? Color.orange : self.skin.warning)
            : (self.skin.isClassic ? Color.green : self.skin.success)
    }
}

struct MemoryDetailView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredWidth: CGFloat = 540
    static let preferredHeight: CGFloat = 560

    @Bindable var model: DashboardModel
    @Bindable var telemetry: MemoryTelemetryController
    let accentColor: Color

    @State private var selectedDate: String?

    private var usage: MemoryUsageSnapshot? {
        self.model.activitySnapshot?.memoryUsage
    }

    private var rangeTotals: MemoryUsageTotals {
        self.usage?.rangeTotals ?? .zero
    }

    private var days: [MemoryDailySummary] {
        Array((self.usage?.days ?? []).sorted { $0.date < $1.date }.suffix(30))
    }

    private var selectedDay: MemoryDailySummary? {
        if let selectedDate,
           let selected = self.days.first(where: { $0.date == selectedDate })
        {
            return selected
        }
        return self.days.last(where: { $0.totals.total > 0 }) ?? self.days.last
    }

    private var selectedTotals: MemoryUsageTotals {
        self.selectedDay?.totals ?? .zero
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Codex 记忆用量")
                    .font(self.skin.title(14))
                    .skinSectionTitle()
                Text("30 天")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
                Spacer()
                Text(self.rangeTotals.total.compactCount)
                    .font(self.skin.dashboardMetric(15))
                    .monospacedDigit()
                Text("token")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
            }

            ZStack {
                self.chart
                if self.rangeTotals.total == 0 {
                    Text(self.emptyStateText)
                        .font(self.skin.body(10.5))
                        .foregroundStyle(self.skin.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .dashboardPopup(self.skin, radius: 6)
                }
            }
            .frame(height: 120)

            if let day = self.selectedDay {
                HStack(alignment: .firstTextBaseline) {
                    Text(day.date)
                        .font(self.skin.dashboardMetric(12, classicDesign: .default))
                    Spacer()
                    Text(day.totals.total.compactCount)
                        .font(self.skin.dashboardMetric(12))
                        .monospacedDigit()
                    Text("token")
                        .font(self.skin.body(10.5))
                        .foregroundStyle(self.skin.secondary)
                }
            }

            HStack(alignment: .top, spacing: 10) {
                MemoryPhaseCard(
                    title: "阶段 1 · 提取",
                    usage: self.selectedTotals.phase1,
                    color: self.phase1Color)
                MemoryPhaseCard(
                    title: "阶段 2 · 整合",
                    usage: self.selectedTotals.phase2,
                    color: self.phase2Color)
            }

            DashboardSeparator()

            VStack(alignment: .leading, spacing: 7) {
                self.statusRow("接收器", value: self.telemetry.receiverState.title)
                self.statusRow("Codex 配置", value: self.telemetry.configurationState.title)
                if let usage = self.usage {
                    self.statusRow(
                        "开始采集",
                        value: usage.collectedFrom.memoryTimestampText)
                    self.statusRow(
                        "最近 OTLP 上报",
                        value: usage.lastReceivedAt?.memoryTimestampText
                            ?? "等待 Codex 连接")
                    self.statusRow(
                        "最近记忆指标上报",
                        value: usage.lastMemoryReceivedAt?.memoryTimestampText
                            ?? "等待记忆指标")
                    self.statusRow(
                        "本地存储",
                        value: "\(usage.observationCount.formatted()) 次观测 · SQLite")
                }
            }
            .font(self.skin.body(10.5))

            Text(self.footerText)
                .font(self.skin.body(9.5))
                .foregroundStyle(self.skin.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if self.telemetry.configurationState.canInstall {
                Button(
                    self.telemetry.configurationState == .needsAnalytics
                        ? "启用 Codex 分析"
                        : "启用记忆指标")
                {
                    self.telemetry.installConfiguration()
                }
            }
            if let message = self.telemetry.configurationErrorMessage {
                Text(message)
                    .font(self.skin.body(9.5))
                    .foregroundStyle(self.skin.isClassic ? .red : self.skin.danger)
            }
        }
        .padding(16)
        .frame(
            width: Self.preferredWidth,
            height: Self.preferredHeight,
            alignment: .topLeading)
        .background(Color.clear)
        .onAppear {
            self.telemetry.refreshConfiguration()
        }
    }

    private var chart: some View {
        let maximum = max(1, self.days.map(\.totals.total).max() ?? 0)
        let ticks = self.axisTickIndices

        return Chart {
            ForEach(Array(self.days.enumerated()), id: \.element.id) { index, day in
                BarMark(
                    x: .value("日期", Double(index)),
                    y: .value("阶段 1", day.phase1.total))
                    .foregroundStyle(
                        day.id == self.selectedDay?.id
                            ? self.phase1Color
                            : self.phase1Color.opacity(self.skin.isClassic ? 0.34 : 0.59))
                    .cornerRadius(self.skin.isClassic ? 2 : self.skin.barRadius)
                BarMark(
                    x: .value("日期", Double(index)),
                    y: .value("阶段 2", day.phase2.total))
                    .foregroundStyle(
                        day.id == self.selectedDay?.id
                            ? self.phase2Color
                            : self.phase2Color.opacity(self.skin.isClassic ? 0.34 : 0.59))
                    .cornerRadius(self.skin.isClassic ? 2 : self.skin.barRadius)
            }

            if let selectedIndex = self.selectedIndex {
                RuleMark(x: .value("选中日期", Double(selectedIndex)))
                    .foregroundStyle(self.phase1Color.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
        }
        .chartPlotStyle { $0.dashboardPlot(self.skin) }
        .chartXAxis {
            AxisMarks(values: ticks) { value in
                AxisGridLine().foregroundStyle(self.skin.isClassic ? Color.secondary.opacity(0.12) : self.skin.grid)
                AxisTick().foregroundStyle(self.skin.isClassic ? Color.secondary.opacity(0.3) : self.skin.axis.opacity(0.5))
                AxisValueLabel {
                    if let rawIndex = value.as(Double.self) {
                        let index = Int(rawIndex.rounded())
                        if self.days.indices.contains(index) {
                            Text(self.days[index].date.shortDateLabel)
                                .font(self.skin.dashboardMetric(9, weight: .regular, classicDesign: .default))
                                .foregroundStyle(self.skin.axis)
                                .offset(x: index == self.days.count - 1 ? -14 : 0)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(self.skin.isClassic ? Color.secondary.opacity(0.12) : self.skin.grid)
                AxisValueLabel {
                    if let tokens = value.as(Int64.self) {
                        Text(tokens.compactCount)
                            .font(self.skin.dashboardMetric(9, weight: .regular, classicDesign: .default))
                            .foregroundStyle(self.skin.axis)
                    }
                }
            }
        }
        .chartYScale(domain: 0 ... maximum)
        .chartXScale(
            domain: -0.6 ... max(0.6, Double(self.days.count - 1) + 0.6),
            range: .plotDimension(startPadding: 12, endPadding: 24))
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case let .active(location) = phase,
                              let plotFrame = proxy.plotFrame
                        else {
                            return
                        }
                        let frame = geometry[plotFrame]
                        guard frame.contains(location), !self.days.isEmpty else { return }
                        let plotX = location.x - frame.minX
                        guard let rawIndex = proxy.value(atX: plotX, as: Double.self) else { return }
                        let index = min(max(Int(rawIndex.rounded()), 0), self.days.count - 1)
                        self.selectedDate = self.days[index].date
                    }
            }
        }
        .transaction { $0.animation = nil }
    }

    private var phase1Color: Color { self.skin.isClassic ? self.accentColor : self.skin.input }
    private var phase2Color: Color { self.skin.isClassic ? Color.blue : self.skin.output }

    private var selectedIndex: Int? {
        guard let selectedDay else { return nil }
        return self.days.firstIndex(where: { $0.id == selectedDay.id })
    }

    private var axisTickIndices: [Double] {
        guard !self.days.isEmpty else { return [] }
        let last = self.days.count - 1
        return Array(Set([0, last / 4, last / 2, last * 3 / 4, last]))
            .sorted()
            .map(Double.init)
    }

    private func statusRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(self.skin.secondary)
            Spacer()
            Text(value).lineLimit(1)
        }
    }

    private var footerText: String {
        if self.telemetry.configurationState == .customOpenTelemetry {
            return "TokenBar 已保留现有 [otel] 配置。可将指标导出器以 JSON 格式指向 \(CodexMemoryConfigurationService.endpoint)，或继续使用自定义收集器。"
        }
        return "统计始于启用后的记忆运行；历史 token 回填与费用归因留空。用量取直方图累计值，观测次数单列。缓存输入和推理输出为子集。"
    }

    private var emptyStateText: String {
        if self.telemetry.configurationState.canInstall {
            return "启用记忆指标后开始采集"
        }
        if self.telemetry.configurationState == .customOpenTelemetry {
            return "请将 Codex 指标导出器指向 TokenBar"
        }
        guard self.telemetry.receiverState.isListening else {
            return "记忆指标接收器待就绪"
        }
        guard self.usage?.lastReceivedAt != nil else {
            return "重启 Codex/ChatGPT 以启用指标"
        }
        return "已连接 · 等待阶段 1 或阶段 2"
    }
}

private struct MemoryPhaseCard: View {
    @Environment(\.tokenBarSkin) private var skin
    let title: String
    let usage: MemoryPhaseUsage
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 3.5)
                    .fill(self.color).frame(width: 7, height: 7)
                Text(self.title)
                    .font(self.skin.body(11, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(self.usage.total.compactCount)
                    .font(self.skin.dashboardMetric(12))
                    .monospacedDigit()
            }
            self.row("输入", self.usage.input)
            self.row("缓存输入", self.usage.cachedInput)
            self.row("缓存写入", self.usage.cacheWriteInput)
            self.row("输出", self.usage.output)
            self.row("推理", self.usage.reasoningOutput)
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .dashboardInset(self.skin, radius: 8)
    }

    private func row(_ label: String, _ value: Int64) -> some View {
        HStack {
            Text(label).foregroundStyle(self.skin.secondary)
            Spacer()
            Text(value.compactCount)
                .font(self.skin.dashboardMetric(10.5, weight: .regular, classicDesign: .default))
                .monospacedDigit()
        }
        .font(self.skin.body(10.5))
    }
}

private extension Date {
    var memoryTimestampText: String {
        self.formatted(
            .dateTime
                .month(.abbreviated)
                .day()
                .year()
                .hour()
                .minute()
                .locale(Locale(identifier: "zh_CN")))
    }

    var memoryRelativeText: String {
        let seconds = max(0, Int(Date().timeIntervalSince(self)))
        return switch seconds {
        case 0 ..< 60: "刚刚"
        case 60 ..< 3_600: "\(seconds / 60) 分钟前"
        case 3_600 ..< 86_400: "\(seconds / 3_600) 小时前"
        default: "\(seconds / 86_400) 天前"
        }
    }
}

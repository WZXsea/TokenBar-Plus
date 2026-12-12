import Charts
import SwiftUI
import TokenBarCore

struct ActivityDetailView: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredWidth: CGFloat = 580
    static let preferredHeight: CGFloat = 540

    @Bindable var model: DashboardModel
    let usesWeekdayWeeklyPacing: Bool
    let accentColor: Color
    let onSelectDate: (String) -> Void

    @State private var selectedDate: String?

    init(
        model: DashboardModel,
        usesWeekdayWeeklyPacing: Bool,
        accentColor: Color,
        initialSelectedDate: String? = nil,
        onSelectDate: @escaping (String) -> Void = { _ in })
    {
        self.model = model
        self.usesWeekdayWeeklyPacing = usesWeekdayWeeklyPacing
        self.accentColor = accentColor
        self._selectedDate = State(initialValue: initialSelectedDate)
        self.onSelectDate = onSelectDate
    }

    private var days: [DailySummary] {
        Array((self.model.visibleActivitySnapshot?.days ?? []).sorted { $0.date < $1.date }.suffix(30))
    }

    private var selectedDay: DailySummary? {
        if let selectedDate,
           let selected = self.days.first(where: { $0.date == selectedDate })
        {
            return selected
        }
        return self.days.last(where: { $0.tokens.total > 0 }) ?? self.days.last
    }

    private var rangeTotals: ActivityTotals? {
        guard let snapshot = self.model.visibleActivitySnapshot else { return nil }
        if let totals = snapshot.rangeTotals {
            return totals
        }

        let tokens = self.days.reduce(TokenBreakdown.zero) { total, day in
            TokenBreakdown(
                input: total.input.saturatingAdd(day.tokens.input),
                output: total.output.saturatingAdd(day.tokens.output),
                cacheRead: total.cacheRead.saturatingAdd(day.tokens.cacheRead),
                cacheWrite: total.cacheWrite.saturatingAdd(day.tokens.cacheWrite),
                reasoning: total.reasoning.saturatingAdd(day.tokens.reasoning))
        }
        return ActivityTotals(
            tokens: tokens,
            costUsd: self.days.reduce(0) { $0 + $1.costUsd },
            requestCount: self.days.reduce(0) { $0 + $1.requestCount },
            sessionCount: self.days.reduce(0) { $0 + $1.sessionCount })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            self.header
            self.chart
                .frame(height: 150)
            if let totals = self.rangeTotals {
                ActivityTotalsBreakdown(
                    totals: totals,
                    performanceText: totals.menuPerformanceText,
                    accentColor: self.accentColor)
            }
            DashboardSeparator()
            if let day = self.selectedDay {
                self.dayDetail(day)
            } else {
                ContentUnavailableView(
                    "等待使用记录",
                    systemImage: "chart.bar",
                    description: Text("扫描本地会话后显示使用记录。"))
            }
        }
        .padding(16)
        .frame(
            width: Self.preferredWidth,
            height: Self.preferredHeight,
            alignment: .topLeading)
        .background(Color.clear)
        .onChange(of: self.selectedDay?.date, initial: true) { _, date in
            if let date {
                self.onSelectDate(date)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("使用记录详情")
                .font(self.skin.title(14))
                .skinSectionTitle()
            Text("30 天")
                .font(self.skin.body(10.5))
                .foregroundStyle(self.skin.secondary)
            Spacer()
            if let totals = self.rangeTotals {
                Text(totals.tokens.total.compactCount)
                    .font(self.skin.dashboardMetric(14))
                    .monospacedDigit()
                Text("token")
                    .font(self.skin.body(10.5))
                    .foregroundStyle(self.skin.secondary)
            }
        }
    }

    private var chart: some View {
        let maximum = max(1, self.days.map(\.tokens.total).max() ?? 0)
        let ticks = self.axisTickIndices
        let color = self.skin.isClassic ? self.accentColor : self.skin.line

        return Chart {
            ForEach(Array(self.days.enumerated()), id: \.element.id) { index, day in
                BarMark(
                    x: .value("日期", Double(index)),
                    y: .value("token", day.tokens.total))
                    .foregroundStyle(
                        day.id == self.selectedDay?.id
                            ? color
                            : color.opacity(self.skin.isClassic ? 0.38 : 0.59))
                    .cornerRadius(self.skin.isClassic ? 2 : self.skin.barRadius)
            }

            if let selectedIndex = self.selectedIndex {
                RuleMark(x: .value("选中日期", Double(selectedIndex)))
                    .foregroundStyle(color.opacity(0.5))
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
                                .font(self.skin.dashboardMetric(9.5, weight: .regular, classicDesign: .default))
                                .foregroundStyle(self.skin.axis)
                                .offset(x: index == self.days.count - 1 ? -14 : 0)
                        }
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(self.skin.isClassic ? Color.secondary.opacity(0.12) : self.skin.grid)
                AxisValueLabel {
                    if let tokens = value.as(Int64.self) {
                        Text(tokens.compactCount)
                            .font(self.skin.dashboardMetric(9.5, weight: .regular, classicDesign: .default))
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

    private func dayDetail(_ day: DailySummary) -> some View {
        let weeklyQuotaUsage = self.model.weeklyQuotaUsage(
            for: self.model.scope.platform,
            on: day.date)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(day.date)
                        .font(self.skin.title(13))
                    Text(
                        [
                            "\(day.sessionCount) 个会话",
                            "\(day.requestCount) 轮次",
                            "缓存 \(day.tokens.cachePercentageText)",
                            day.menuPerformanceText,
                        ]
                        .compactMap(\.self)
                        .joined(separator: " · "))
                        .font(self.skin.body(10.5))
                        .foregroundStyle(self.skin.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(day.tokens.total.compactCount)
                            .font(self.skin.dashboardMetric(13))
                            .monospacedDigit()
                        Text(day.costUsd.costText(tokenTotal: day.tokens.total))
                            .font(self.skin.dashboardMetric(11, classicDesign: .monospaced))
                            .foregroundStyle(self.skin.cost)
                    }
                    if let weeklyQuotaUsage {
                        WeeklyQuotaUsageLabel(
                            usage: weeklyQuotaUsage,
                            usesWeekdayWeeklyPacing: self.usesWeekdayWeeklyPacing,
                            accentColor: self.accentColor)
                    }
                }
            }

            Text("模型")
                .font(self.skin.body(10.5, weight: .semibold))
                .foregroundStyle(self.skin.secondary)

            if day.models.isEmpty {
                Text("刷新使用记录后可载入模型明细。")
                    .font(self.skin.body(11))
                    .foregroundStyle(self.skin.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            } else if day.models.count <= 3 {
                self.modelRows(day)
                    .frame(maxHeight: 125, alignment: .top)
            } else {
                ScrollView {
                    self.modelRows(day)
                }
                .frame(height: 125)
            }
        }
    }

    private func modelRows(_ day: DailySummary) -> some View {
        VStack(spacing: 7) {
            ForEach(Array(day.models.enumerated()), id: \.offset) { _, model in
                ActivityModelRow(
                    usage: model,
                    maximumTokens: day.models.map(\.tokens.total).max() ?? 1,
                    accentColor: self.accentColor)
            }
        }
    }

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
}

private struct ActivityModelRow: View {
    @Environment(\.tokenBarSkin) private var skin
    let usage: DailyModelSummary
    let maximumTokens: Int64
    let accentColor: Color

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(self.usage.model)
                        .font(self.skin.body(11.5, weight: .medium))
                        .lineLimit(1)
                    Text(
                        "\(self.usage.provider) · \(self.usage.requestCount) 轮次 · "
                            + "\(self.usage.sessionCount) 个会话")
                        .font(self.skin.body(9.5))
                        .foregroundStyle(self.skin.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(self.usage.tokens.total.compactCount)
                    .font(self.skin.dashboardMetric(10.5))
                    .monospacedDigit()
                Text("缓存 \(self.usage.tokens.cachePercentageText)")
                    .font(self.skin.dashboardMetric(10, weight: .regular, classicDesign: .monospaced))
                    .foregroundStyle(self.skin.secondary)
                Text(self.usage.costUsd.costText(tokenTotal: self.usage.tokens.total))
                    .font(self.skin.dashboardMetric(10.5, classicDesign: .monospaced))
                    .foregroundStyle(self.skin.cost)
            }

            GeometryReader { proxy in
                let shape = RoundedRectangle(cornerRadius: self.skin.isClassic ? 1.5 : self.skin.barRadius)
                shape
                    .fill(self.skin.isClassic ? Color.secondary.opacity(0.1) : self.skin.track)
                    .overlay(alignment: .leading) {
                        shape
                            .fill((self.skin.isClassic ? self.accentColor : self.skin.accent).opacity(0.72))
                            .frame(width: proxy.size.width * self.fraction)
                    }
                    .dashboardMeter(self.skin)
            }
            .frame(height: 3)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .dashboardInset(self.skin, radius: 6)
    }

    private var fraction: CGFloat {
        guard self.maximumTokens > 0 else { return 0 }
        return CGFloat(self.usage.tokens.total) / CGFloat(self.maximumTokens)
    }
}

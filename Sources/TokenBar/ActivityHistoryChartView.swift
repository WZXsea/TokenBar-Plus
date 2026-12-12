import Charts
import SwiftUI
import TokenBarCore

struct ActivitySummarySection: View {
    @Environment(\.tokenBarSkin) private var skin
    static let preferredHeight: CGFloat = 188
    let state: DashboardSourceState<ActivitySnapshot>
    let accentColor: Color
    let showsChevron: Bool
    var model: DashboardModel? = nil
    var platform: TokenPlatform? = nil
    @Bindable var filters: DashboardFilters
    @State private var hoveredID: String? = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["TOKENBAR_DEMO_HISTORY_HOVER"]
        #else
        return nil
        #endif
    }()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var focusedID: String? { self.hoveredID ?? self.filters.selectedID }

    private var historyState: DashboardSourceState<ActivitySnapshot>? { self.model?.history }
    private var isExtendedReady: Bool { self.filters.range != .year || self.historyState?.value != nil }
    private var presentation: ActivityHistoryPresentation {
        let days = self.filters.range == .year ? self.model?.historyDays(for: self.platform) ?? self.state.value?.days ?? [] : self.state.value?.days ?? []
        let zone = self.model?.historyTimeZone ?? self.state.value.flatMap { TimeZone(identifier: $0.timezone) } ?? TimeZone(secondsFromGMT: 0)!
        return ActivityHistoryPresentation(days: days, range: self.filters.range, now: self.state.value?.generatedAt ?? Date(), timeZone: zone)
    }

    var body: some View {
        let source = self.presentation
        let data = source.excludingModels(self.filters.hiddenModels)
        let labeledDates = Set(self.axisIDs(data))
        let models = source.modelTotals.map(\.model)
        let colors = self.skin.modelSeriesColors(models, classicAccent: self.accentColor)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text("使用记录").font(self.skin.title(12)).skinSectionTitle()
                DashboardSegmentedPicker(title: "时间范围", selection: Self.historySelection(self.$filters.range, model: self.model),
                    choices: ActivityHistoryRange.allCases, label: \.title)
                .frame(width: 92)
                .help(self.filters.range.subtitle)
                Spacer(minLength: 2)
                Text(self.filters.range == .year ? "近 12 个月 · 本机" : self.filters.range.subtitle)
                    .font(self.skin.body(8))
                    .foregroundStyle(self.skin.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(self.isExtendedReady ? data.totalTokens.compactCount : "—")
                    .font(self.skin.dashboardMetric(13)).monospacedDigit()
                Text(self.filters.hiddenModels.isDisjoint(with: Set(source.modelTotals.map(\.model))) ? "token" : "已选 token")
                    .font(self.skin.body(10)).foregroundStyle(self.skin.secondary)
                if self.showsChevron { Image(systemName: "chevron.right").font(self.skin.body(8, weight: .semibold)).foregroundStyle(self.skin.tertiary) }
            }
            ZStack(alignment: .topLeading) {
                Chart {
                    ForEach(data.buckets) { bucket in
                        ForEach(source.modelTotals) { model in
                            let tokens = bucket.models.first(where: { $0.model == model.model })?.tokens ?? 0
                            BarMark(x: .value("日期", bucket.id), y: .value("token", tokens))
                                .foregroundStyle(by: .value("模型", model.model))
                                .opacity(self.focusedID == nil || bucket.id == self.focusedID ? 0.88 : 0.4)
                        }
                    }
                }
                .chartForegroundStyleScale(domain: models, range: models.map { colors[$0] ?? self.skin.secondary })
                .chartLegend(.hidden)
                .chartXScale(domain: data.buckets.map(\.id))
                .chartYScale(domain: 0 ... max(1, data.maximumTokens))
                .chartPlotStyle { $0.dashboardPlot(self.skin) }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(self.skin.isClassic ? Color.secondary.opacity(0.12) : self.skin.grid)
                        AxisValueLabel {
                            if let count = value.as(Int64.self) {
                                Text(count.compactCount)
                                    .font(self.skin.dashboardMetric(8, weight: .regular, classicDesign: .default))
                                    .foregroundStyle(self.skin.axis)
                            }
                        }
                    }
                }
                .chartXAxis {
                    // Charts may emit every categorical value even when explicit marks are requested.
                    // Gate the label itself so all ranges retain only start, middle and end dates.
                    AxisMarks(values: data.buckets.map(\.id)) { value in
                        if let key = value.as(String.self), labeledDates.contains(key) {
                            AxisValueLabel {
                                Text(self.axisLabel(key))
                                    .font(self.skin.dashboardMetric(8, weight: .regular, classicDesign: .default))
                                    .foregroundStyle(self.skin.axis)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(coordinateSpace: .local) { location in
                                guard let frame = proxy.plotFrame else { return }
                                let plot = geometry[frame]
                                guard plot.contains(location),
                                      let key = proxy.value(atX: location.x - plot.minX, as: String.self) else { return }
                                self.filters.selectedID = self.filters.selectedID == key ? nil : key
                            }
                            .onContinuousHover { phase in
                            switch phase {
                            case let .active(location):
                                guard let frame = proxy.plotFrame else { self.hoveredID = nil; return }
                                let plot = geometry[frame]
                                guard plot.contains(location) else { self.hoveredID = nil; return }
                                self.hoveredID = proxy.value(atX: location.x - plot.minX, as: String.self)
                            case .ended: self.hoveredID = nil
                            }
                        }
                    }
                }
                .opacity(self.isExtendedReady ? 1 : 0.3)
                if let bucket = data.buckets.first(where: { $0.id == self.focusedID }), self.isExtendedReady {
                    self.bucketTooltip(bucket, colors: colors)
                        .padding(.leading, 31)
                        .padding(.trailing, 2)
                        .allowsHitTesting(false)
                }
                if !self.isExtendedReady {
                    VStack(spacing: 3) {
                        Text(self.historyState?.errorMessage ?? "正在加载近 12 个月…")
                        if self.historyState?.errorMessage != nil {
                            Button("重新加载") { Task { await self.model?.loadHistoryIfNeeded() } }.buttonStyle(.plain)
                        }
                    }
                    .font(self.skin.body(10)).foregroundStyle(self.skin.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if data.totalTokens == 0 {
                    Text(source.totalTokens > 0 ? "点击下方图例选择模型" : self.state.isRefreshing ? "正在加载…" : "暂无使用记录")
                        .font(self.skin.body(10)).foregroundStyle(self.skin.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(height: 101)
            .help(self.focusedHelp(data))
            .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.4), value: self.filters.hiddenModels)
            self.modelLegend(source: source, visible: data, colors: colors)
                .frame(height: 40)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .help("\(self.filters.range.subtitle)；\(self.filters.range == .year ? "每柱为一个月，仅本机记录，约每 5 分钟更新" : "每柱为一天")；按模型堆叠，点击图例隐藏或恢复模型，柱体和坐标轴同步调整。悬停查看可见模型用量、费用及全体轮数；图例左右滚动查看更多模型。")
        .onChange(of: self.filters.range) { self.hoveredID = nil }
        .onChange(of: self.platform) { self.hoveredID = nil }
        .task(id: "\(self.filters.range.rawValue)-\(self.model?.historyRevision ?? 0)-\(self.platform?.rawValue ?? "all")-\((self.state.value?.generatedAtMs ?? 0) / 300_000)") {
            if self.filters.range == .year { await self.model?.loadHistoryIfNeeded() }
        }
    }

    private func percentage(_ tokens: Int64, total: Int64) -> String {
        guard total > 0 else { return "0%" }
        let fraction = min(100, max(0, Double(tokens) / Double(total) * 100))
        return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), fraction)
    }

    private func modelLegend(source: ActivityHistoryPresentation, visible: ActivityHistoryPresentation,
                             colors: [String: Color]) -> some View {
        let focus = visible.buckets.first { $0.id == self.focusedID }
        let usages = focus?.models ?? visible.modelTotals
        let total = focus?.tokens ?? visible.totalTokens
        return GeometryReader { geometry in
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHGrid(rows: [GridItem(.fixed(14), spacing: 2), GridItem(.fixed(14), spacing: 2)], alignment: .top, spacing: 10) {
                    ForEach(source.modelTotals) { model in
                        let usage = usages.first { $0.model == model.model }
                        let hidden = self.filters.hiddenModels.contains(model.model)
                        Button {
                            if hidden { self.filters.hiddenModels.remove(model.model) }
                            else { self.filters.hiddenModels.insert(model.model) }
                        } label: {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 1)
                                    .fill(colors[model.model] ?? self.skin.secondary).frame(width: 3, height: 12)
                                Text(model.model).lineLimit(1).truncationMode(.middle).strikethrough(hidden)
                                Spacer(minLength: 2)
                                Text(hidden ? "已隐藏" : self.percentage(usage?.tokens ?? 0, total: total)).monospacedDigit()
                                    .font(hidden ? self.skin.body(8.5) : self.skin.dashboardMetric(8.5, weight: .regular, classicDesign: .default))
                                    .foregroundStyle(self.skin.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(hidden ? 0.4 : 1)
                        .font(self.skin.body(8.5))
                        .frame(width: max(1, (geometry.size.width - 10) / 2), alignment: .leading)
                        .help(hidden ? "点击恢复 \(model.model)" : "点击隐藏 \(model.model)\n\(focus?.id ?? self.filters.range.subtitle) · \((usage?.tokens ?? 0).compactCount) token · \((usage?.costUsd ?? 0).usdText) · 可见模型占比 \(self.percentage(usage?.tokens ?? 0, total: total))")
                        .accessibilityLabel("\(model.model)，\(hidden ? "已隐藏，点击恢复" : "显示中，点击隐藏")")
                        .accessibilityAddTraits(hidden ? [] : .isSelected)
                    }
                }
                .padding(.bottom, 8)
            }
        }
        .opacity(self.isExtendedReady ? 1 : 0.3)
        .help("\(focus?.id ?? self.filters.range.subtitle)的可见模型 Token 占比；点击图例隐藏或恢复模型，点击柱体可固定日期，再次点击恢复。左右滚动查看更多模型，悬停查看 Token 和费用。")
    }

    private func bucketTooltip(_ bucket: ActivityHistoryBucket, colors: [String: Color]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(bucket.id) · \(bucket.tokens.compactCount) token · \(bucket.costUsd.usdText) · 全体 \(bucket.requestCount) 轮")
                .font(self.skin.body(9, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
            ForEach(bucket.models.sorted { $0.tokens > $1.tokens }.prefix(3)) { usage in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 0 : 2)
                        .fill(colors[usage.model] ?? self.skin.secondary).frame(width: 4, height: 4)
                    Text(usage.model).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    Text("\(usage.tokens.compactCount) · \(usage.costUsd.usdText) · \(self.percentage(usage.tokens, total: bucket.tokens))")
                        .font(self.skin.dashboardMetric(8, weight: .regular, classicDesign: .default))
                        .monospacedDigit().fixedSize()
                }
                .font(self.skin.body(8))
            }
            if bucket.models.count > 3 {
                Text("另 \(bucket.models.count - 3) 个模型 · 下方图例查看").font(self.skin.body(8)).foregroundStyle(self.skin.secondary)
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 4)
        .dashboardPopup(self.skin, radius: 4)
    }

    private func focusedHelp(_ data: ActivityHistoryPresentation) -> String {
        guard let bucket = data.buckets.first(where: { $0.id == self.focusedID }) else {
            return "按模型堆叠的 Token 用量；悬停柱体查看模型明细，下方图例展示整个时段的模型占比。"
        }
        return (["\(bucket.id) · \(bucket.tokens.compactCount) token · \(bucket.costUsd.usdText) · 全体 \(bucket.requestCount) 轮"]
            + bucket.models.map {
                "\($0.model)：\($0.tokens.compactCount) token · \($0.costUsd.usdText) · \(self.percentage($0.tokens, total: bucket.tokens))"
            }).joined(separator: "\n")
    }

    /// Menu item hosts can receive control actions before SwiftUI starts appearance tasks.
    /// Start the on-demand fetch from the selection action as well as the appearance task.
    @MainActor
    static func historySelection(
        _ selection: Binding<ActivityHistoryRange>,
        model: DashboardModel?
    ) -> Binding<ActivityHistoryRange> {
        Binding(
            get: { selection.wrappedValue },
            set: { range in
                selection.wrappedValue = range
                if range == .year {
                    Task { await model?.loadHistoryIfNeeded() }
                }
            })
    }

    private func axisIDs(_ data: ActivityHistoryPresentation) -> [String] {
        guard !data.buckets.isEmpty else { return [] }
        let last = data.buckets.count - 1
        return Array(Set([0, last / 2, last])).sorted().map { data.buckets[$0].id }
    }
    private func axisLabel(_ key: String) -> String {
        self.filters.range == .year ? String(key.dropFirst(2)).replacingOccurrences(of: "-", with: "/") : key.shortDateLabel
    }
}

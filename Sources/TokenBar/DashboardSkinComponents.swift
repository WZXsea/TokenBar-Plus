import SwiftUI

extension TokenBarSkinStyle {
    func dashboardMetric(
        _ size: CGFloat,
        weight: Font.Weight = .semibold,
        classicDesign: Font.Design = .rounded
    ) -> Font {
        self.isClassic ? .system(size: size, weight: weight, design: classicDesign) : self.metric(size, weight: weight)
    }

    var weeklyQuotaColor: Color { self.isClassic ? .blue : self.accent }
    var sessionQuotaColor: Color {
        self.isClassic ? Color(red: 0.06, green: 0.73, blue: 0.51) : self.success
    }

    /// Call with the full set in display order so filtering cannot reassign a series.
    func modelSeriesColors(_ models: [String], classicAccent: Color, lead: Color? = nil) -> [String: Color] {
        let series = self.series
        var palette = lead.map { [$0] } ?? []
        if lead != nil && (self.id == .celadon || self.id == .pop) {
            // The first swatch is a close relative of the lead ink in these palettes.
            palette.append(contentsOf: series.dropFirst())
            palette.append(contentsOf: series.prefix(1))
        } else {
            palette.append(contentsOf: series)
        }

        var result: [String: Color] = [:]
        var used: Set<Color> = []
        if models.contains("未分类") {
            result["未分类"] = self.secondary
            used.insert(self.secondary)
        }
        var swatches = palette.makeIterator()
        var extensionIndex = 0
        for model in models where result[model] == nil {
            if self.isClassic {
                let original = SpeedTrendChartView.modelColor(model: model, accentColor: classicAccent)
                if used.insert(original).inserted {
                    result[model] = original
                    continue
                }
            }
            while result[model] == nil {
                let color: Color
                if let swatch = swatches.next() {
                    color = swatch
                } else {
                    let hue = (0.13 + 0.61803398875 * Double(extensionIndex)).truncatingRemainder(dividingBy: 1)
                    let brightness = self.isDark ? 0.94 : 0.64
                    color = Color(hue: hue, saturation: extensionIndex.isMultiple(of: 2) ? 0.72 : 0.49, brightness: brightness)
                    extensionIndex += 1
                }
                if used.insert(color).inserted { result[model] = color }
            }
        }
        return result
    }
}

struct DashboardSegmentedPicker<Selection: Hashable>: View {
    @Environment(\.tokenBarSkin) private var skin
    let title: String
    @Binding var selection: Selection
    let choices: [Selection]
    let label: (Selection) -> String

    var body: some View {
        if self.skin.isClassic {
            Picker(self.title, selection: self.$selection) {
                ForEach(self.choices, id: \.self) { choice in Text(self.label(choice)).tag(choice) }
            }
            .pickerStyle(.segmented)
            .controlSize(.mini)
            .labelsHidden()
        } else {
            HStack(spacing: 2) {
                ForEach(self.choices, id: \.self) { choice in
                    Button {
                        self.selection = choice
                    } label: {
                        Text(self.label(choice))
                            .font(self.skin.body(9.5, weight: self.selection == choice ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(height: 16)
                            .skinSelection(self.selection == choice)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(self.selection == choice ? .isSelected : [])
                }
            }
            .background {
                if !self.skin.usesUnderline {
                    TokenBarSkinShape(skin: self.skin, radius: self.skin.controlRadius).fill(self.skin.surface)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(self.title)
        }
    }
}

struct DashboardSeparator: View {
    @Environment(\.tokenBarSkin) private var skin

    var body: some View {
        if self.skin.isClassic {
            Divider()
        } else {
            Rectangle()
                .fill(self.skin.hasCards ? Color.clear : self.skin.divider)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func dashboardPopup(_ skin: TokenBarSkinStyle, radius: CGFloat) -> some View {
        self.background {
            if skin.isClassic {
                RoundedRectangle(cornerRadius: radius).fill(.regularMaterial)
            } else {
                let shape = TokenBarSkinShape(skin: skin, radius: skin.controlRadius)
                shape.fill(skin.elevated)
                    .overlay(shape.strokeBorder(skin.border, lineWidth: skin.borderWidth))
            }
        }
    }

    func dashboardInset(_ skin: TokenBarSkinStyle, radius: CGFloat) -> some View {
        self.background {
            if skin.isClassic {
                RoundedRectangle(cornerRadius: radius).fill(Color.secondary.opacity(0.055))
            } else {
                let shape = TokenBarSkinShape(skin: skin, radius: skin.controlRadius)
                shape.fill(skin.surface)
                    .overlay(shape.strokeBorder(skin.border, lineWidth: skin.borderWidth))
            }
        }
    }

    @ViewBuilder
    func dashboardMeter(_ skin: TokenBarSkinStyle) -> some View {
        if skin.usesSegmentedMeter {
            self.mask {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.32)))
                    var bars = Path()
                    for x in stride(from: 0.0, to: size.width, by: 6) {
                        bars.addRect(CGRect(x: x, y: 0, width: 4.5, height: size.height))
                    }
                    context.fill(bars, with: .color(.white))
                }
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func dashboardPlot(_ skin: TokenBarSkinStyle) -> some View {
        switch skin.chartStyle {
        case .steps where skin.id == .vfd, .dots:
            self.mask { DashboardPlotMask(dots: skin.chartStyle == .dots) }
                .background { DashboardChartGrid(skin: skin) }
        case .line, .steps, .prism, .sonar:
            self.background { DashboardChartGrid(skin: skin) }
        case .standard, .ink:
            self
        }
    }
}

struct DashboardChartGrid: View {
    let skin: TokenBarSkinStyle

    var body: some View {
        Canvas { context, size in
            switch self.skin.chartStyle {
            case .steps where self.skin.id == .vfd, .dots:
                var cells = Path()
                let horizontalStep: CGFloat = self.skin.id == .vfd ? 9 : 7
                let verticalStep: CGFloat = self.skin.id == .vfd ? 9 : 5
                for x in stride(from: 3.0, to: size.width, by: horizontalStep) {
                    for y in stride(from: 3.0, to: size.height, by: verticalStep) {
                        let cell = CGRect(x: x, y: y, width: 1, height: 1)
                        if self.skin.chartStyle == .dots { cells.addEllipse(in: cell) } else { cells.addRect(cell) }
                    }
                }
                context.fill(cells, with: .color(self.skin.id == .vfd ? self.skin.grid.opacity(0.65) : self.skin.grid))
            case .line, .steps, .prism, .sonar:
                var grid = Path()
                let step: CGFloat = self.skin.chartStyle == .sonar || self.skin.id == .amber ? 28 : 14
                for x in stride(from: step, to: size.width, by: step) {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                if self.skin.chartStyle != .sonar {
                    for y in stride(from: step, to: size.height, by: step) {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                }
                context.stroke(grid, with: .color(self.skin.id == .amber ? self.skin.grid.opacity(0.72) : self.skin.grid), lineWidth: 0.5)
            case .standard, .ink:
                break
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep a solid silhouette under the cutouts so short marks and small stacked slices remain legible.
private struct DashboardPlotMask: View {
    let dots: Bool

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(self.dots ? 0.42 : 0.64)))
            var cells = Path()
            let step: CGFloat = self.dots ? 5 : 9
            for y in stride(from: size.height - step, through: -step, by: -step) {
                if self.dots {
                    for x in stride(from: 0.0, to: size.width, by: 4) {
                        cells.addEllipse(in: CGRect(x: x, y: y, width: 3.3, height: 3.3))
                    }
                } else {
                    cells.addRect(CGRect(x: 0, y: y, width: size.width, height: step - 1.3))
                }
            }
            context.fill(cells, with: .color(.white))
        }
    }
}

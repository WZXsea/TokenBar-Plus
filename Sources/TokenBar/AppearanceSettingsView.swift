import AppKit
import SwiftUI
import TokenBarCore

struct AppearanceSettingsView: View {
    @Bindable var settings: TokenBarSettings
    @Binding var showsPreferences: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var systemDark: Bool { self.colorScheme == .dark }

    private var selectedSkin: TokenBarSkinID {
        self.settings.appearance.resolvedID(isDark: self.systemDark)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DisclosureGroup(isExpanded: self.$showsPreferences) {
                self.preferences
                    .padding(.top, 12)
            } label: {
                HStack {
                    Text("外观偏好")
                    Spacer()
                    Text(self.settings.appearance.followsSystem ? "跟随系统明暗" : self.selectedSkin.displayName)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))

            LazyVGrid(columns: [
                GridItem(.flexible(minimum: 120), spacing: 12, alignment: .top),
                GridItem(.flexible(minimum: 120), spacing: 12, alignment: .top),
            ], alignment: .leading, spacing: 12) {
                ForEach(TokenBarSkinID.allCases) { id in
                    let skin = TokenBarSkinStyle(
                        id: id,
                        systemDark: self.systemDark,
                        preferences: self.settings.appearance,
                        classicAccent: self.settings.theme.color)
                    AppearanceSkinCard(skin: skin, selected: id == self.selectedSkin) {
                        self.settings.appearance.select(id, isDark: self.systemDark)
                    }
                }
            }
        }
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsToggle("跟随系统明暗模式", isOn: self.$settings.appearance.followsSystem)

            if self.settings.appearance.followsSystem {
                self.skinPicker("浅色模式主题", selection: self.$settings.appearance.lightSkin)
                self.skinPicker("深色模式主题", selection: self.$settings.appearance.darkSkin)
                Text(self.systemDark ? "点击卡片会更换深色模式主题。" : "点击卡片会更换浅色模式主题。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            SettingsToggle("显示背景纹理", isOn: self.$settings.appearance.textureEnabled)
            SettingsToggle("使用紧凑布局", isOn: self.$settings.appearance.compact)

            if self.selectedSkin.supportsTransparency {
                SettingsRow("玻璃背景不透明度") {
                    HStack {
                        Slider(value: self.$settings.appearance.glassOpacity, in: 0 ... 1) {
                            Text("玻璃背景不透明度")
                        }
                        .labelsHidden()
                        .frame(maxWidth: 150)
                        Text(self.settings.appearance.glassOpacity, format: .percent.precision(.fractionLength(0)))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 36, alignment: .trailing)
                    }
                }
            }

            if self.selectedSkin == .glass {
                SettingsPicker("经典主题颜色", selection: self.$settings.theme) {
                    ForEach(TokenBarTheme.allCases) { theme in
                        Label {
                            Text(theme.displayName)
                        } icon: {
                            Circle().fill(theme.color).frame(width: 9, height: 9)
                        }
                        .tag(theme)
                    }
                }
            }

            HStack {
                Spacer()
                Button("恢复默认外观") {
                    self.settings.resetAppearance()
                }
            }
        }
    }

    private func skinPicker(_ title: String, selection: Binding<TokenBarSkinID>) -> some View {
        SettingsPicker(title, selection: selection) {
            ForEach(TokenBarSkinID.allCases) { id in
                Text(id.displayName).tag(id)
            }
        }
    }
}

private struct AppearanceSkinCard: View {
    let skin: TokenBarSkinStyle
    let selected: Bool
    let select: () -> Void

    @Environment(\.self) private var environment
    @State private var hovered = false

    var body: some View {
        let selectionColor = self.selected ? self.selectionColor : .clear
        Button(action: self.select) {
            VStack(alignment: .leading, spacing: 8) {
                AppearanceSkinThumbnail(skin: self.skin)
                    .accessibilityHidden(true)

                HStack(alignment: .top, spacing: 5) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(self.skin.id.displayName)
                            .font(.callout)
                        Text(self.skin.id.englishName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if self.selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(selectionColor)
                            .accessibilityHidden(true)
                    }
                }

                self.swatches
                    .accessibilityHidden(true)
            }
            .padding(7)
            .contentShape(Rectangle())
            .background(
                self.hovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025),
                in: RoundedRectangle(cornerRadius: 11))
            .overlay {
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(
                        self.selected ? selectionColor : Color.primary.opacity(0.11),
                        lineWidth: self.selected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .onHover { self.hovered = $0 }
        .help(self.skin.id.summary)
        .accessibilityLabel("\(self.skin.id.displayName)，\(self.skin.id.englishName)")
        .accessibilityHint(self.skin.id.summary)
        .accessibilityAddTraits(self.selected ? .isSelected : [])
    }

    private var selectionColor: Color {
        var color = self.skin.swatch.resolve(in: self.environment)
        let backdrop = Color(nsColor: .windowBackgroundColor).resolve(in: self.environment)
        let accentLuminance = Self.luminance(color)
        let backdropLuminance = Self.luminance(backdrop)
        let contrast = (max(accentLuminance, backdropLuminance) + 0.05)
            / (min(accentLuminance, backdropLuminance) + 0.05)
        let minimumContrast: Float = 3.5
        guard contrast < minimumContrast else { return Color(color) }

        let dark = self.environment.colorScheme == .dark
        let target = dark
            ? (backdropLuminance + 0.05) * minimumContrast - 0.05
            : (backdropLuminance + 0.05) / minimumContrast - 0.05
        let endpoint: Float = dark ? 1 : 0
        let mix = min(1, max(0, (target - accentLuminance) / (endpoint - accentLuminance)))
        color.linearRed += (endpoint - color.linearRed) * mix
        color.linearGreen += (endpoint - color.linearGreen) * mix
        color.linearBlue += (endpoint - color.linearBlue) * mix
        return Color(color)
    }

    private static func luminance(_ color: Color.Resolved) -> Float {
        0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
    }

    private var swatches: some View {
        let colors = [self.skin.background, self.skin.swatch, self.skin.seriesColor(1), self.skin.cost]
        return HStack(spacing: 4) {
            ForEach(colors.indices, id: \.self) { index in
                let shape = RoundedRectangle(cornerRadius: self.skin.usesSquareLegend ? 1 : 3)
                shape
                    .fill(colors[index])
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.13), lineWidth: 0.5)
                    }
                    .frame(width: 19, height: 7)
            }
        }
    }
}

private struct AppearanceSkinThumbnail: View {
    let skin: TokenBarSkinStyle

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = TokenBarSkinShape(skin: self.skin, radius: self.skin.cornerRadius * 0.72)
        VStack(alignment: .leading, spacing: self.skin.compact ? 4 : 7) {
            HStack(spacing: 4) {
                Text("TokenBar")
                    .font(self.skin.title(11, weight: .regular))
                    .lineLimit(1)
                    .foregroundStyle(self.skin.primary)
                Spacer(minLength: 2)
                Text("速率")
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .skinSelection(true)
                Text("额度")
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .skinSelection(false)
            }
            .font(self.skin.body(8))

            if !self.skin.hasCards {
                Rectangle()
                    .fill(self.skin.divider)
                    .frame(height: max(0.5, self.skin.borderWidth))
            }

            HStack(spacing: 6) {
                self.thumbnailPanel("生成速率") {
                    AppearanceSkinPlot(skin: self.skin)
                        .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity)

                self.thumbnailPanel("用量进度") {
                    self.meter
                }
                .frame(width: 58)
            }
            .frame(height: self.skin.compact ? 52 : 61)
        }
        .padding(8)
        .frame(height: 104)
        .background {
            ZStack {
                if self.skin.isClassic, !self.reduceTransparency {
                    self.glassMaterial
                }
                TokenBarSkinBackdrop(skin: self.skin)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(self.skin.border, lineWidth: self.skin.borderWidth)
        }
        .tokenBarSkin(self.skin)
    }

    private var glassMaterial: some View {
        ZStack {
            self.skin.background
            RadialGradient(
                colors: [self.skin.accent.opacity(0.54), .clear],
                center: .topLeading, startRadius: 0, endRadius: 148)
            RadialGradient(
                colors: [self.skin.seriesColor(1).opacity(0.40), .clear],
                center: .bottomTrailing, startRadius: 0, endRadius: 116)
            Rectangle()
                .fill(.thinMaterial)
                .opacity(0.82)
        }
        .accessibilityHidden(true)
    }

    private func thumbnailPanel<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let shape = TokenBarSkinShape(skin: self.skin, radius: min(7, self.skin.cardRadius))
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(self.skin.body(8))
                .foregroundStyle(self.skin.secondary)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(5)
        .background(self.skin.hasCards ? self.skin.surface : .clear, in: shape)
        .overlay {
            if self.skin.hasCards {
                shape.strokeBorder(self.skin.border, lineWidth: self.skin.borderWidth)
            }
        }
    }

    @ViewBuilder
    private var meter: some View {
        if self.skin.usesSegmentedMeter {
            VStack(spacing: 3) {
                self.segmentedMeter(active: 6, color: self.skin.accent)
                self.segmentedMeter(active: 4, color: self.skin.cost)
            }
        } else {
            ZStack {
                Circle().strokeBorder(self.skin.track, lineWidth: self.skin.ringWidth / 2)
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(self.skin.accent, style: StrokeStyle(lineWidth: self.skin.ringWidth / 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: self.skin.accent.opacity(0.45), radius: min(3, self.skin.glow))
                Circle()
                    .trim(from: 0, to: 0.42)
                    .stroke(self.skin.cost, lineWidth: self.skin.ringWidth / 3)
                    .rotationEffect(.degrees(-90))
                    .padding(5)
            }
            .frame(width: 28, height: 28)
        }
    }

    private func segmentedMeter(active: Int, color: Color) -> some View {
        HStack(spacing: 1.4) {
            ForEach(0 ..< 8) { index in
                Rectangle()
                    .fill(index < active ? color : self.skin.track)
            }
        }
        .frame(height: 4)
        .shadow(color: color.opacity(0.35), radius: min(2, self.skin.glow))
    }
}

private struct AppearanceSkinPlot: View {
    let skin: TokenBarSkinStyle

    // Normalized shapes illustrate the chart style without reporting sample telemetry.
    private static let heights: [CGFloat] = [0.21, 0.34, 0.28, 0.66, 0.47, 0.73, 0.61, 0.82, 0.67]

    var body: some View {
        Canvas { context, size in
            self.drawGrid(in: context, size: size)
            switch self.skin.chartStyle {
            case .dots:
                self.drawDots(in: context, size: size)
            case .steps:
                self.drawSteps(in: context, size: size)
            case .standard, .line, .ink, .prism, .sonar:
                self.drawCurve(in: context, size: size)
            }
        }
    }

    private func drawGrid(in context: GraphicsContext, size: CGSize) {
        for fraction: CGFloat in [0.2, 0.6, 0.98] {
            let y = fraction * size.height
            context.stroke(Path {
                $0.move(to: CGPoint(x: 0, y: y))
                $0.addLine(to: CGPoint(x: size.width, y: y))
            }, with: .color(self.skin.grid), lineWidth: 0.5)
        }
    }

    private func drawDots(in context: GraphicsContext, size: CGSize) {
        let spacing = size.width / CGFloat(Self.heights.count)
        let diameter = min(3.3, spacing * 0.62)
        let levels = 5
        for (index, height) in Self.heights.enumerated() {
            for level in 0 ..< levels {
                let filled = CGFloat(level) / CGFloat(levels) < height
                let color = filled ? self.skin.line : self.skin.track
                context.fill(Path(ellipseIn: CGRect(
                    x: (CGFloat(index) + 0.5) * spacing - diameter / 2,
                    y: size.height - CGFloat(level + 1) * size.height / CGFloat(levels),
                    width: diameter,
                    height: diameter)), with: .color(color))
            }
        }
    }

    private func drawSteps(in context: GraphicsContext, size: CGSize) {
        let spacing = size.width / CGFloat(Self.heights.count)
        for (index, height) in Self.heights.enumerated() {
            let levels = 5
            for level in 0 ..< levels where CGFloat(level) / CGFloat(levels) < height {
                context.fill(Path(CGRect(
                    x: CGFloat(index) * spacing + 0.8,
                    y: size.height - CGFloat(level + 1) * size.height / CGFloat(levels),
                    width: max(1, spacing - 2),
                    height: 2.5)), with: .color(self.skin.line.opacity(0.85)))
            }
        }
    }

    private func drawCurve(in context: GraphicsContext, size: CGSize) {
        let points = Self.heights.enumerated().map {
            CGPoint(
                x: CGFloat($0.offset) * size.width / CGFloat(Self.heights.count - 1),
                y: (1 - $0.element) * size.height)
        }
        let curve = SpeedTrendChartGeometry.curve(points: points)
        var area = curve
        area.addLine(to: CGPoint(x: size.width, y: size.height))
        area.addLine(to: CGPoint(x: 0, y: size.height))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(
            Gradient(colors: [self.skin.area, self.skin.area.opacity(0.08)]),
            startPoint: .zero,
            endPoint: CGPoint(x: 0, y: size.height)))
        context.stroke(curve, with: .color(self.skin.line), style: StrokeStyle(
            lineWidth: max(0.8, self.skin.lineWidth), lineCap: .round, lineJoin: .round))

        if self.skin.chartStyle == .prism || self.skin.chartStyle == .sonar {
            let underset = points.map { CGPoint(x: $0.x, y: $0.y * 0.71 + size.height * 0.29) }
            context.stroke(
                SpeedTrendChartGeometry.curve(points: underset),
                with: .color(self.skin.seriesColor(1)), lineWidth: 0.9)
        }
    }
}

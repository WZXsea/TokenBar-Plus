import AppKit
import SwiftUI
import TokenBarCore

enum TokenBarChartStyle: String, Sendable {
    case standard, line, steps, dots, ink, prism, sonar
}

/// Resolve the catalogue once. No colour parsing, disk access or asset loading
/// is needed in a chart draw pass, hover event or animation frame.
private struct SkinPalette: Sendable {
    let definition: TokenBarSkinDefinition
    let colors: [String: Color]
    let series: [Color]
    let onAccent: Color
    let onSelected: Color

    init(_ definition: TokenBarSkinDefinition) {
        self.definition = definition
        self.colors = definition.colors.mapValues(Self.color)
        self.series = definition.series.map(Self.color)
        self.onAccent = Self.ink(over: definition.colors["accent"] ?? "#000000")
        self.onSelected = Self.ink(over: definition.colors["selected"] ?? "#000000")
    }

    private static func channels(_ hex: String) -> [Double] {
        let rgb = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
    }

    private static func color(_ hex: String) -> Color {
        let rgb = Self.channels(hex)
        return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    private static func ink(over hex: String) -> Color {
        let rgb = Self.channels(hex).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let light = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
        return light > 0.179 ? .black : .white
    }
}

struct TokenBarSkinStyle: Equatable, Sendable {
    static let classic = Self(id: .glass, systemDark: false)
    private static let palettes = TokenBarSkinDefinition.builtIns.mapValues(SkinPalette.init)
    let id: TokenBarSkinID
    let isDark: Bool
    let compact: Bool
    let textureEnabled: Bool
    let glassOpacity: Double
    private let classicAccent: Color
    private var palette: SkinPalette? { Self.palettes[self.id] }
    var definition: TokenBarSkinDefinition? { self.palette?.definition }
    var isClassic: Bool { self.id == .glass }
    var scheme: ColorScheme { self.isDark ? .dark : .light }
    var texture: String { self.textureEnabled ? (self.definition?.texture ?? "none") : "none" }
    var decoration: String { self.definition?.decoration ?? "plain" }
    var typeface: String { self.definition?.typeface ?? "system" }
    var selection: String { self.definition?.selection ?? "native" }
    var cornerRadius: CGFloat { self.definition?.windowRadius ?? 14 }
    var cardRadius: CGFloat { self.definition?.cardRadius ?? 10 }
    var controlRadius: CGFloat { self.definition?.controlRadius ?? 6 }
    var borderWidth: CGFloat { self.definition?.stroke ?? 0.5 }
    var barRadius: CGFloat { self.definition?.barRadius ?? 2 }
    var glow: CGFloat { self.definition?.glow ?? 0 }
    var lineWidth: CGFloat { self.decoration == "index" ? 2.2 : self.usesSegmentedMeter ? 1.5 : 1.8 }
    var ringWidth: CGFloat { self.usesSegmentedMeter ? 6 : self.chartStyle == .sonar ? 5.5 : 5 }
    var hasCards: Bool { self.definition?.sections == "cards" || self.definition?.sections == "sticker" }
    var usesUnderline: Bool { self.selection == "underline" }
    var usesSquareLegend: Bool { ["stripes", "index", "led", "chamfer", "zine"].contains(self.decoration) }
    var usesSegmentedMeter: Bool { self.chartStyle == .steps || self.chartStyle == .prism }
    var chartStyle: TokenBarChartStyle { TokenBarChartStyle(rawValue: self.definition?.chart ?? "") ?? .standard }

    init(id: TokenBarSkinID, systemDark: Bool, preferences: TokenBarAppearancePreferences = .init(),
         classicAccent: Color = .accentColor) {
        self.id = Self.palettes[id] == nil ? .glass : id
        self.isDark = self.id.isDark ?? systemDark
        self.compact = preferences.compact
        self.textureEnabled = preferences.textureEnabled
        self.glassOpacity = preferences.glassOpacity
        self.classicAccent = classicAccent
    }

    @MainActor
    init(settings: TokenBarSettings, systemDark: Bool) {
        self.init(id: settings.appearance.resolvedID(isDark: systemDark),
                  systemDark: systemDark, preferences: settings.appearance,
                  classicAccent: settings.theme.color)
    }

    @MainActor
    static func current(settings: TokenBarSettings) -> Self {
        let dark = (NSApp?.effectiveAppearance ?? NSAppearance.currentDrawing()).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return Self(settings: settings, systemDark: dark)
    }

    private func color(_ key: String, _ fallback: Color) -> Color {
        self.isClassic ? fallback : (self.palette?.colors[key] ?? fallback)
    }

    var background: Color { self.color("background", self.isDark ? Color(white: 0.15) : Color(white: 0.96)) }
    var surface: Color { self.color("surface", Color.primary.opacity(0.065)) }
    var elevated: Color { self.color("elevated", Color(nsColor: .controlBackgroundColor)) }
    var primary: Color { self.color("primary", .primary) }
    var secondary: Color { self.color("secondary", .secondary) }
    var tertiary: Color { self.isClassic ? .secondary.opacity(0.78) : self.secondary }
    var accent: Color { self.color("accent", self.classicAccent) }
    var success: Color { self.color("success", .green) }
    var warning: Color { self.color("warning", .orange) }
    var danger: Color { self.color("danger", .red) }
    var divider: Color { self.color("divider", Color(nsColor: .separatorColor)) }
    var border: Color { self.color("border", Color(nsColor: .separatorColor)) }
    var hover: Color { self.primary.opacity(self.isDark ? 0.105 : 0.075) }
    var selected: Color { self.color("selected", self.accent.opacity(0.14)) }
    var onSelected: Color { self.isClassic ? .primary : (self.palette?.onSelected ?? .primary) }
    var onAccent: Color { self.isClassic ? .white : (self.palette?.onAccent ?? .white) }
    var track: Color { self.isClassic ? Color.primary.opacity(0.09) : self.primary.opacity(self.isDark ? 0.125 : 0.105) }
    var grid: Color { self.divider }
    var axis: Color { self.secondary }
    var cost: Color { self.isClassic ? TokenBarVisualStyle.costAccentColor : self.warning }
    var badge: Color { self.color("badge", Color(nsColor: TokenBarVisualStyle.tierBadgeAccentNSColor)) }
    var speed: Color { self.color("speed", self.accent) }
    var line: Color { self.color("line", self.accent) }
    var area: Color { self.line.opacity(self.isDark ? 0.2 : 0.13) }
    var swatch: Color { self.color("accent", self.classicAccent) }
    var series: [Color] { self.palette?.series ?? [.blue, .orange, .green, .purple] }
    var input: Color { self.seriesColor(0) }
    var output: Color { self.seriesColor(1) }
    var cache: Color { self.seriesColor(2) }
    var reasoning: Color { self.seriesColor(3) }

    func seriesColor(_ index: Int) -> Color {
        let values = self.series
        return values[Int(index.magnitude % UInt(values.count))]
    }

    func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: self.typeface == "mono" ? .monospaced : .default)
    }

    func title(_ size: CGFloat = 13, weight: Font.Weight = .semibold) -> Font {
        switch self.typeface {
        case "song": .custom("STSongti-SC-Bold", fixedSize: size + 0.5)
        case "serif": .system(size: size, weight: weight, design: .serif)
        case "poster": .system(size: size, weight: .bold)
        default: self.body(size, weight: weight)
        }
    }

    func metric(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        let design: Font.Design = switch self.typeface {
        case "serif", "song": .serif
        case "mono": .monospaced
        case "rounded": .rounded
        default: .default
        }
        let metricWeight: Font.Weight = self.typeface == "poster" && size >= 17 ? .heavy : weight
        return .system(size: size, weight: metricWeight, design: design).monospacedDigit()
    }
}

private struct TokenBarSkinKey: EnvironmentKey {
    static let defaultValue = TokenBarSkinStyle.classic
}

extension EnvironmentValues {
    var tokenBarSkin: TokenBarSkinStyle {
        get { self[TokenBarSkinKey.self] }
        set { self[TokenBarSkinKey.self] = newValue }
    }
}

extension View {
    func tokenBarSkin(_ skin: TokenBarSkinStyle) -> some View {
        self.foregroundStyle(skin.primary, skin.secondary, skin.tertiary)
            .tint(skin.accent)
            .environment(\.colorScheme, skin.scheme)
            .environment(\.tokenBarSkin, skin)
    }

    func tokenBarAppearance(_ settings: TokenBarSettings) -> some View {
        self.modifier(LiveSkinModifier(settings: settings))
    }

    func skinSectionTitle() -> some View { self.modifier(SkinSectionTitle()) }

    func skinSelection(_ selected: Bool, hovered: Bool = false) -> some View {
        self.modifier(SkinSelection(selected: selected, hovered: hovered))
    }
}

private struct LiveSkinModifier: ViewModifier {
    let settings: TokenBarSettings
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let style = TokenBarSkinStyle(settings: self.settings, systemDark: self.scheme == .dark)
        content.tokenBarSkin(style)
            .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.18), value: style)
    }
}

private struct SkinSectionTitle: ViewModifier {
    @Environment(\.tokenBarSkin) private var skin

    func body(content: Content) -> some View {
        if self.skin.isClassic {
            content
        } else {
            HStack(spacing: 5) {
                if ["stripes", "led", "chamfer"].contains(self.skin.decoration) {
                    Rectangle().fill(self.skin.accent).frame(width: 2.5, height: 12)
                        .shadow(color: self.skin.accent.opacity(0.55), radius: self.skin.glow)
                } else if self.skin.decoration == "index" {
                    Circle().fill(self.skin.input).frame(width: 6, height: 6)
                } else if self.skin.decoration == "seal" {
                    RoundedRectangle(cornerRadius: 1).fill(self.skin.badge).frame(width: 4, height: 11)
                }
                content.font(self.skin.title()).foregroundStyle(self.skin.primary)
            }
        }
    }
}

private struct SkinSelection: ViewModifier {
    @Environment(\.tokenBarSkin) private var skin
    @Environment(\.isEnabled) private var isEnabled
    @State private var over = false
    let selected: Bool
    let hovered: Bool

    private var activeText: Color {
        self.skin.usesUnderline || self.skin.selection == "outline" ? self.skin.accent : self.skin.onSelected
    }

    func body(content: Content) -> some View {
        let shape = TokenBarSkinShape(skin: self.skin, radius: self.skin.controlRadius)
        let over = self.isEnabled && (self.hovered || self.over)
        content
            .foregroundStyle(self.selected ? self.activeText : (over ? self.skin.primary : self.skin.secondary))
            .background {
                if self.skin.usesUnderline {
                    shape.fill(over ? self.skin.hover : .clear)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(self.selected ? self.skin.accent : Color.clear).frame(height: 2)
                        }
                } else {
                    shape.fill(self.selected ? self.skin.selected : (over ? self.skin.hover : .clear))
                        .overlay {
                            if self.selected && ["outline", "sticker"].contains(self.skin.selection) {
                                shape.strokeBorder(self.skin.selection == "sticker" ? self.skin.border : self.skin.accent,
                                                   lineWidth: self.skin.borderWidth)
                            }
                        }
                        .shadow(color: self.selected && self.skin.selection == "sticker" ? self.skin.border : .clear,
                                radius: 0, x: 1.25, y: 1.25)
                }
            }
            .opacity(self.isEnabled ? 1 : 0.55)
            .onHover { self.over = $0 }
    }
}

struct TokenBarSkinShape: InsettableShape {
    let chamfer: Bool
    let radius: CGFloat
    private var inset: CGFloat = 0

    init(skin: TokenBarSkinStyle, radius: CGFloat) {
        self.chamfer = skin.decoration == "chamfer"
        self.radius = radius
    }

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.inset += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let b = rect.insetBy(dx: self.inset, dy: self.inset)
        guard b.width > 0 && b.height > 0 else { return Path() }
        let r = max(0, min(self.radius - self.inset, b.width / 2, b.height / 2))
        if !self.chamfer {
            return Path(roundedRect: b, cornerRadius: r, style: .continuous)
        }
        var path = Path()
        path.move(to: CGPoint(x: b.minX + r, y: b.minY))
        path.addLine(to: CGPoint(x: b.maxX, y: b.minY))
        path.addLine(to: CGPoint(x: b.maxX, y: b.maxY - r))
        path.addLine(to: CGPoint(x: b.maxX - r, y: b.maxY))
        path.addLine(to: CGPoint(x: b.minX, y: b.maxY))
        path.addLine(to: CGPoint(x: b.minX, y: b.minY + r))
        path.closeSubpath()
        return path
    }
}

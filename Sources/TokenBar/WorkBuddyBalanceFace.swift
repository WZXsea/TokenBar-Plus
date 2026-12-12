import SwiftUI
import TokenBarCore

struct WorkBuddySandSource: Equatable {
    let name: String
    let amount: Double
    let fraction: Double
    let color: Color

    private static let plan = "套餐基础积分"
    private static let planBonus = "套餐赠送积分"
    private static let benefit = "平台奖励积分"
    private static let purchase = "购买积分"
    private static let model = "模型专属积分"
    private static let unclassified = "未分类"
    private static let order = [plan, planBonus, benefit, purchase, model]

    var compactName: String {
        switch self.name {
        case Self.plan: "套餐基础"
        case Self.planBonus: "套餐赠送"
        case Self.benefit: "奖励"
        case Self.purchase: "购买"
        case Self.model: "模型专属"
        default: self.name
        }
    }

    var percentText: String {
        if self.fraction < 0.001 { return "<0.1%" }
        return min(1, self.fraction).formatted(.percent.precision(.fractionLength(1)))
    }

    static func sources(for credits: WorkBuddyAccountCredits) -> [Self] {
        let balance = credits.remaining
        guard balance.isFinite, balance > 0,
              credits.groups.allSatisfy({ $0.remaining.isFinite && $0.remaining >= 0 })
        else { return [] }

        let accounted = credits.groups.reduce(0) { $0 + $1.remaining }
        let noise = min(1e-9, balance * 1e-12, balance.ulp * Double(credits.groups.count))
        // Keep excess below half a displayed unit for both the portal balance and the legend percentage.
        let roundingAllowance = min(0.005, balance * 0.0005)
        guard accounted.isFinite, accounted - balance <= roundingAllowance + noise else { return [] }

        var amounts: [String: Double] = [:]
        for group in credits.groups where group.remaining > 0 {
            let name = Self.sourceName(group.name)
            if !name.isEmpty, name != Self.unclassified {
                amounts[name, default: 0] += group.remaining
            }
        }
        guard !amounts.isEmpty else { return [] }
        let names = Self.order.filter { amounts[$0] != nil }
            + amounts.keys.filter { !Self.order.contains($0) }.sorted()
        let classified = names.reduce(0) { $0 + (amounts[$1] ?? 0) }
        let remainder = balance - classified
        if remainder > noise {
            amounts[Self.unclassified] = remainder
        }
        return (names + (amounts[Self.unclassified] == nil ? [] : [Self.unclassified])).compactMap { name in
            amounts[name].map { amount in
                Self(name: name, amount: amount, fraction: amount / balance, color: Self.color(for: name))
            }
        }
    }

    static func sourceName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return switch trimmed {
        case "plan_base": Self.plan
        case "plan_bonus": Self.planBonus
        case "benefit": Self.benefit
        case "addon": Self.purchase
        case "model_exclusive": Self.model
        default: trimmed
        }
    }

    private static func color(for name: String) -> Color {
        switch name {
        case Self.plan: return Color(red: 0.847, green: 0.635, blue: 0.349)
        case Self.planBonus: return Color(red: 0.780, green: 0.456, blue: 0.312)
        case Self.benefit: return Color(red: 0.471, green: 0.702, blue: 0.627)
        case Self.purchase: return Color(red: 0.686, green: 0.608, blue: 0.776)
        case Self.model: return Color(red: 0.407, green: 0.614, blue: 0.760)
        case Self.unclassified: return Color(red: 0.60, green: 0.60, blue: 0.60)
        default:
            let hue = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
            return Color(hue: Double(hue % 360) / 360, saturation: 0.38, brightness: 0.76)
        }
    }
}

/// Keep a single baseline and accessibility value while giving the fractional part less weight on screen.
struct WorkBuddyNumberText: View {
    let value: String
    let size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    @Environment(\.tokenBarSkin) private var skin

    var body: some View {
        var number = AttributedString(self.value)
        if let separator = number.range(of: Locale.autoupdatingCurrent.decimalSeparator ?? ".") {
            let digits = number.characters[separator.upperBound...].prefix(while: \.isWholeNumber)
            if !digits.isEmpty {
                number[separator.lowerBound..<digits.endIndex].font = self.numberFont(max(8, self.size * 0.68))
            }
        }
        return Text(number).font(self.numberFont(self.size))
    }

    private func numberFont(_ size: CGFloat) -> Font {
        let font = self.skin.isClassic
            ? Font.system(size: size, weight: self.weight, design: self.design)
            : self.skin.metric(size, weight: self.weight)
        return font.monospacedDigit()
    }
}

struct WorkBuddySandSwatch: View {
    let color: Color
    @Environment(\.tokenBarSkin) private var skin

    var body: some View {
        Group {
            if self.skin.usesSquareLegend {
                Rectangle().fill(self.color)
                    .overlay(Rectangle().strokeBorder(self.skin.primary.opacity(0.45), lineWidth: 0.5))
            } else {
                Circle().fill(self.color)
                    .overlay {
                        if !self.skin.isClassic {
                            Circle().strokeBorder(self.skin.primary.opacity(0.45), lineWidth: 0.5)
                        }
                    }
            }
        }
        .frame(width: 5, height: 5)
    }
}

struct WorkBuddyBalanceFace: View {
    let balance: Double
    let sources: [WorkBuddySandSource]
    let showsSources: Bool
    let isStale: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func preferredHeight(for sources: [WorkBuddySandSource]) -> CGFloat {
        sources.count > 3 ? CGFloat((sources.count + 2) / 3) * 24 : 45
    }

    var body: some View {
        let show = self.showsSources && !self.sources.isEmpty
        WorkBuddyBalanceInk(balance: self.balance, sources: self.sources, isStale: self.isStale,
                            position: show ? 1 : 0)
            .id(self.reduceMotion)
            .animation(self.reduceMotion || self.sources.isEmpty ? nil : .linear(duration: 0.78), value: show)
            .accessibilityRepresentation {
                if show {
                    Text(self.sources.map { source in
                        "\(source.name) \(WorkBuddyBalanceInk.amountText(source.amount)) 积分，\(source.percentText)"
                    }.joined(separator: "；"))
                } else {
                    Text("\(self.isStale ? "上次采样余额" : "可用余额") \(WorkBuddyBalanceInk.amountText(self.balance)) 积分")
                }
            }
    }
}

private struct WorkBuddyBalanceInk: View, Animatable {
    let balance: Double
    let sources: [WorkBuddySandSource]
    let isStale: Bool
    @Environment(\.tokenBarSkin) private var skin
    nonisolated var position: Double

    nonisolated var animatableData: Double {
        get { self.position }
        set { self.position = newValue }
    }

    var body: some View {
        let density = WorkBuddySandTexture.smooth(abs(2 * self.position - 1))
        Group {
            if self.position >= 0.5, !self.sources.isEmpty {
                self.composition
            } else {
                self.total
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: WorkBuddyBalanceFace.preferredHeight(for: self.sources), alignment: .bottom)
        .transition(.identity)
        .mask {
            if density == 1 {
                Rectangle()
            } else {
                Canvas { context, size in
                    guard let mask = WorkBuddySandTexture.image(density: density) else { return }
                    context.draw(Image(decorative: mask, scale: 1).interpolation(.none),
                                 in: CGRect(origin: .zero, size: size))
                }
            }
        }
    }

    private var total: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(self.isStale ? "上次采样余额" : "可用余额")
                .font(self.skin.body(11)).foregroundStyle(self.labelColor).fixedSize()
            Spacer(minLength: 2)
            WorkBuddyNumberText(value: Self.amountText(self.balance), size: 23, weight: .medium)
                .foregroundStyle(self.skin.isClassic ? Color.primary : self.skin.accent)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text("积分").font(self.skin.body(10.5)).foregroundStyle(self.labelColor).fixedSize()
        }
    }

    private var composition: some View {
        let compact = self.sources.count > 3
        let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: 4),
                            count: min(self.sources.count, 3))
        return LazyVGrid(columns: columns, spacing: 0) {
            ForEach(self.sources, id: \.name) { source in
                VStack(spacing: compact ? 0 : 1) {
                    HStack(spacing: 3) {
                        WorkBuddySandSwatch(color: source.color)
                        Text(source.compactName).foregroundStyle(self.labelColor)
                    }
                    .font(self.skin.body(compact ? 9 : 10.5))
                    if compact {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            self.amount(source, size: 10)
                            self.percent(source, size: 8.5)
                        }
                    } else {
                        self.amount(source, size: 14)
                        self.percent(source, size: 10)
                    }
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                .frame(height: compact ? 24 : 45)
            }
        }
    }

    private func amount(_ source: WorkBuddySandSource, size: CGFloat) -> some View {
        WorkBuddyNumberText(value: Self.amountText(source.amount), size: size, weight: .medium)
    }

    private func percent(_ source: WorkBuddySandSource, size: CGFloat) -> some View {
        WorkBuddyNumberText(value: source.percentText, size: size).foregroundStyle(self.labelColor)
    }

    private var labelColor: Color { self.skin.isClassic ? .secondary : self.skin.secondary }

    static func amountText(_ amount: Double) -> String {
        guard amount.isFinite, amount >= 0 else { return "—" }
        return amount > 0 && amount < 0.01 ? "<0.01" : amount.formatted(.number.precision(.fractionLength(0...2)))
    }
}

private enum WorkBuddySandTexture {
    private static let width = 338
    private static let height = 68
    private static let texture = (0 ..< width * height).map { index -> Double in
        let x = Double(index % width) / 1.5
        let y = Double(index / width) / 1.5
        let patch = 0.5 + 0.24 * sin(x / 8.1 + sin(y / 7.4)) + 0.19 * cos(y / 5.7 - x / 14)
        let seed = (UInt32(index) &+ 2_891_336_453) &* 2_891_336_453
        let noise = Double((seed ^ (seed >> 16)) & 0xffff) / 65_535
        return 0.62 * patch + 0.38 * noise
    }

    static func image(density: Double) -> CGImage? {
        var pixels = Data(count: Self.texture.count * 4)
        pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for (index, grain) in Self.texture.enumerated() {
                let fibre = Self.smooth((density * 1.32 - grain) / 0.32)
                bytes[index * 4 + 3] = UInt8((255 * (0.33 * density + 0.67 * fibre)).rounded())
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Self.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    static func smooth(_ progress: Double) -> Double {
        let t = min(1, max(0, progress))
        return t * t * (3 - 2 * t)
    }
}

import SwiftUI
import TokenBarCore

struct WorkBuddyHourglass: View {
    let reading: WorkBuddyCreditReading
    let menuOpenedAt: Date?
    let sources: [WorkBuddySandSource]
    let todayCharge: WorkBuddyDailyCharge?
    let shakeToken: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.tokenBarSkin) private var skin
    @StateObject private var sand = WorkBuddyPhysicalSand()
    @State private var flow = WorkBuddyHourglassFlow.idle

    private struct Presentation: Equatable {
        let menuOpenedAt: Date?
        let dark: Bool
        let reduceMotion: Bool
        let sample: WorkBuddyHourglassSample
        let sources: [WorkBuddySandSource]

        var allowsMotion: Bool { menuOpenedAt != nil && !reduceMotion }
    }

    private struct LedgerWait: Equatable {
        let flow: WorkBuddyHourglassFlow
        let sources: [WorkBuddySandSource]
    }

    var body: some View {
        let sample = WorkBuddyHourglassSample(reading: self.reading, todayCharge: self.todayCharge)
        let state = Presentation(menuOpenedAt: self.menuOpenedAt, dark: self.colorScheme == .dark,
                                 reduceMotion: self.reduceMotion, sample: sample, sources: self.sources)
        let snapshot = self.sand.snapshot ?? WorkBuddyPhysicalSand.still(
            frame: sample.frame, sources: self.sources, dark: state.dark)
        Canvas { context, size in
            var artwork = context
            let scale = min(size.width / 104, size.height / 128)
            artwork.translateBy(x: (size.width - 104 * scale) / 2, y: (size.height - 128 * scale) / 2)
            artwork.scaleBy(x: scale, y: scale)
            WorkBuddyHourglassArtwork(dark: state.dark).draw(sand: snapshot.image, skin: self.skin, in: artwork)
        }
        .aspectRatio(104.0 / 128.0, contentMode: .fit)
        .preference(key: WorkBuddyVisibleSand.self,
                    value: .init(upper: snapshot.upperAnchor, lower: snapshot.lowerAnchor))
        .accessibilityHidden(true)
        .onChange(of: state, initial: true) { previous, incoming in
            self.observe(previous: previous, incoming: incoming)
        }
        .onChange(of: self.shakeToken) {
            if state.allowsMotion { self.sand.tap() }
        }
        .task(id: LedgerWait(flow: self.flow, sources: self.sources)) {
            // A balance can also drop through expiry. Show the new ratio if the ledger stays unchanged.
            guard case .awaitingCharge = self.flow else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self.activate(state)
        }
        .onDisappear {
            self.flow = .idle
            self.sand.cancel()
        }
    }

    private func observe(previous: Presentation, incoming: Presentation) {
        if previous.menuOpenedAt != incoming.menuOpenedAt { self.sand.cancel() }
        guard previous.menuOpenedAt == incoming.menuOpenedAt, previous.dark == incoming.dark,
              previous.reduceMotion == incoming.reduceMotion, incoming.allowsMotion,
              previous != incoming else {
            self.flow = .idle
            self.activate(incoming)
            return
        }
        self.flow = self.flow.observing(previous: previous.sample, incoming: incoming.sample,
                                        menuOpenedAt: incoming.menuOpenedAt, reduceMotion: incoming.reduceMotion, start: .now)
        switch self.flow {
        case let .transferring(transfer):
            self.sand.transfer(to: transfer.to, sources: incoming.sources)
        case .awaitingCharge:
            break
        case .idle:
            self.activate(incoming)
        }
    }

    private func activate(_ state: Presentation) {
        self.sand.activate(frame: state.sample.frame, sources: state.sources, dark: state.dark,
                           allowsMotion: state.allowsMotion)
    }
}

struct WorkBuddyVisibleSand: PreferenceKey {
    struct Anchors: Equatable {
        let upper: WorkBuddySandAnchor?
        let lower: WorkBuddySandAnchor?
    }

    static let defaultValue = Anchors(upper: nil, lower: nil)
    static func reduce(value: inout Anchors, nextValue: () -> Anchors) {
        let anchors = nextValue()
        if anchors.upper != nil || anchors.lower != nil { value = anchors }
    }
}

struct WorkBuddyHourglassSample: Equatable {
    let reading: WorkBuddyCreditReading
    let todayCharge: WorkBuddyDailyCharge?

    var reportedCharge: Double? {
        guard self.reading.isCurrentDay, let todayCharge, todayCharge.coverage != .unknown,
              let amount = todayCharge.amount, amount.isFinite, amount >= 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = self.reading.timeZone
        return calendar.isDate(todayCharge.date, inSameDayAs: self.reading.sampledAt) ? amount : nil
    }

    var frame: WorkBuddyHourglassFrame {
        let balance = max(0, self.reading.balance)
        let spent = self.reportedCharge ?? 0
        let largest = max(balance, spent)
        guard largest.isFinite, largest > 0 else { return WorkBuddyHourglassFrame(upper: 0, lower: 0) }
        let upper = balance / largest
        let lower = spent / largest
        let total = upper + lower
        return WorkBuddyHourglassFrame(upper: upper / total, lower: lower / total,
                                      partial: spent > 0 && self.todayCharge?.coverage == .partial)
    }
}

struct WorkBuddyHourglassFrame: Equatable {
    let upper: Double
    let lower: Double
    var partial = false
}

enum WorkBuddyHourglassFlow: Equatable {
    case idle
    case awaitingCharge(before: WorkBuddyHourglassSample, reading: WorkBuddyCreditReading, menuOpenedAt: Date)
    case transferring(WorkBuddyHourglassTransfer)

    var transfer: WorkBuddyHourglassTransfer? {
        if case let .transferring(transfer) = self { return transfer }
        return nil
    }

    func observing(previous: WorkBuddyHourglassSample, incoming: WorkBuddyHourglassSample, menuOpenedAt: Date?,
                   reduceMotion: Bool, start: Date) -> Self {
        guard let menuOpenedAt, !reduceMotion else { return .idle }
        var before = previous
        if case let .awaitingCharge(original, reading, openedAt) = self,
           previous.reading == reading, incoming.reading == reading, openedAt == menuOpenedAt {
            if previous == incoming { return self }
            before = original
        }
        if let transfer = WorkBuddyHourglassTransfer(
            previous: before, incoming: incoming, menuOpenedAt: menuOpenedAt, reduceMotion: reduceMotion,
            start: start) {
            return .transferring(transfer)
        }

        // The balance and ledger are published separately. Remember the previous balance until the ledger catches up.
        if WorkBuddyHourglassTransfer.isNewDrop(from: previous.reading, to: incoming.reading,
                                              menuOpenedAt: menuOpenedAt, start: start),
           previous.todayCharge?.coverage == .complete, incoming.todayCharge?.coverage == .complete,
           let amount = previous.reportedCharge, incoming.reportedCharge == amount {
            return .awaitingCharge(before: previous, reading: incoming.reading, menuOpenedAt: menuOpenedAt)
        }
        return .idle
    }
}

struct WorkBuddyHourglassTransfer: Equatable {
    let from: WorkBuddyHourglassFrame
    let to: WorkBuddyHourglassFrame

    init?(previous: WorkBuddyHourglassSample, incoming: WorkBuddyHourglassSample, menuOpenedAt: Date?,
          reduceMotion: Bool, start: Date) {
        let reading = incoming.reading
        guard let menuOpenedAt, !reduceMotion,
              Self.isNewDrop(from: previous.reading, to: reading, menuOpenedAt: menuOpenedAt, start: start),
              previous.todayCharge?.coverage == .complete, incoming.todayCharge?.coverage == .complete,
              let previousCharge = previous.reportedCharge, let incomingCharge = incoming.reportedCharge,
              incomingCharge > previousCharge,
              abs((previous.reading.balance - reading.balance) - (incomingCharge - previousCharge)) < 0.005
        else { return nil }

        self.from = previous.frame
        self.to = incoming.frame
        guard self.from.upper > self.to.upper, self.from.lower < self.to.lower else { return nil }
    }

    static func isNewDrop(from previous: WorkBuddyCreditReading, to incoming: WorkBuddyCreditReading,
                          menuOpenedAt: Date, start: Date) -> Bool {
        guard incoming.isDecrease(from: previous), incoming.sampledAt > menuOpenedAt, incoming.sampledAt <= start else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = incoming.timeZone
        return calendar.isDate(incoming.sampledAt, inSameDayAs: start)
            && calendar.isDate(previous.sampledAt, inSameDayAs: incoming.sampledAt)
    }
}

struct WorkBuddyHourglassArtwork {
    private struct Caps {
        let side: Path
        let face: Path
    }

    let dark: Bool

    static func spentColor(dark: Bool) -> Color {
        Self.color(dark ? 0xe88696 : 0xb54f61)
    }

    func draw(sand: CGImage, skin: TokenBarSkinStyle, in context: GraphicsContext) {
        let frameInk = skin.isClassic ? self.color(0x554b3e, 0xd1c2a9)
            : (skin.usesSquareLegend ? skin.primary : skin.accent.opacity(0.78))
        let glass = skin.isClassic ? self.color(0xe4efec, 0x344740) : skin.surface
        let glassEdge = skin.isClassic ? self.color(0x9ab7af, 0x86a49c) : skin.accent
        let glassLight = skin.isClassic ? self.color(0xffffff, 0xc5dcd3)
            : (skin.isDark ? skin.accent.opacity(0.75) : .white)
        let capFace = skin.isClassic ? self.color(0xe7c691, 0xb09470) : skin.elevated
        let capSide = skin.isClassic ? self.color(0xb18b55, 0x806c50) : skin.background
        let grainLight = skin.isClassic ? self.color(0xffe5b1, 0xffe1aa) : skin.accent
        let glassWidth = skin.isClassic ? 1.65 : max(1.25, skin.borderWidth)
        let capWidth = skin.isClassic ? 1.45 : max(1, skin.borderWidth)

        context.fill(Path(ellipseIn: CGRect(x: 17, y: 116.8, width: 72, height: 4.4)),
                     with: .color(frameInk.opacity(0.09)))
        context.fill(Self.bulb, with: .color(glass))
        if !skin.isClassic, skin.hasCards || skin.glow > 0 {
            context.fill(Self.bulb, with: .linearGradient(
                Gradient(colors: [skin.accent.opacity(0.15), .clear, skin.accent.opacity(0.08)]),
                startPoint: CGPoint(x: 28, y: 18), endPoint: CGPoint(x: 79, y: 112)))
        }
        context.stroke(Self.bulb, with: .color(frameInk), style: StrokeStyle(lineWidth: glassWidth, lineJoin: .round))

        context.drawLayer { bulb in
            bulb.clip(to: Self.bulb)
            bulb.fill(Self.glassFacet, with: .color(glassEdge.opacity(skin.isClassic ? 0.26 : 0.12)))
            bulb.draw(Image(decorative: sand, scale: 1), in: CGRect(x: 0, y: 0, width: 104, height: 128))
            bulb.stroke(Self.glassGlintUpper, with: .color(glassLight.opacity(0.83)),
                        style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
            bulb.stroke(Self.glassGlintLower, with: .color(glassLight.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        for cap in Self.caps {
            let outline = StrokeStyle(lineWidth: capWidth, lineJoin: .round)
            context.fill(cap.side, with: .color(capSide))
            context.stroke(cap.side, with: .color(frameInk), style: outline)
            context.fill(cap.face, with: .color(capFace))
            context.stroke(cap.face, with: .color(frameInk), style: outline)
        }
        if !skin.isClassic, skin.usesSegmentedMeter {
            context.stroke(Self.capGlints, with: .color(grainLight), style: StrokeStyle(lineWidth: 0.9, dash: [3, 2]))
        } else {
            context.stroke(Self.capGlints, with: .color(grainLight), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
        }
    }

    private func color(_ light: UInt32, _ dark: UInt32) -> Color {
        Self.color(self.dark ? dark : light)
    }

    private static func color(_ hex: UInt32) -> Color {
        return Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                     blue: Double(hex & 255) / 255)
    }

    private static let bulb = polygon(
        (17 ... 111).map { y in (52 + Self.halfWidth(at: Double(y)), Double(y)) }
        + (17 ... 111).reversed().map { y in (52 - Self.halfWidth(at: Double(y)), Double(y)) })

    static func halfWidth(at y: Double) -> Double {
        let t = min(1, max(0, max(62 - y, y - 66) / 45))
        return 1.55 + (34 - 1.55) * t * (2 - t)
    }

    private static let glassFacet = Path { path in
        path.addLines([CGPoint(x: 76, y: 14), CGPoint(x: 96, y: 13), CGPoint(x: 96, y: 114),
                       CGPoint(x: 74, y: 114)])
        path.addQuadCurve(to: CGPoint(x: 62, y: 76), control: CGPoint(x: 85, y: 96))
        path.addQuadCurve(to: CGPoint(x: 65, y: 110), control: CGPoint(x: 85, y: 99))
        path.addLines([CGPoint(x: 88, y: 110), CGPoint(x: 88, y: 19)])
        path.closeSubpath()
    }

    private static let glassGlintUpper = Path { path in
        path.move(to: CGPoint(x: 22, y: 21))
        path.addQuadCurve(to: CGPoint(x: 32, y: 43), control: CGPoint(x: 22.8, y: 32.5))
        path.move(to: CGPoint(x: 35, y: 47))
        path.addLine(to: CGPoint(x: 37, y: 49))
    }

    private static let glassGlintLower = Path { path in
        path.move(to: CGPoint(x: 22.5, y: 103))
        path.addQuadCurve(to: CGPoint(x: 28, y: 89), control: CGPoint(x: 24, y: 95))
    }

    private static let caps = [
        Caps(side: polygon([(12, 14), (17, 10), (87, 10), (92, 14), (90, 17), (14, 17)]),
             face: polygon([(12, 14), (17, 10), (87, 10), (92, 14)])),
        Caps(side: polygon([(12, 114), (16, 110), (88, 110), (92, 114), (90, 118), (14, 118)]),
             face: polygon([(12, 114), (16, 110), (88, 110), (92, 114)])),
    ]

    private static let capGlints = Path { path in
        path.addLines([CGPoint(x: 19, y: 11.7), CGPoint(x: 48, y: 11.7)])
        path.move(to: CGPoint(x: 19, y: 111.7))
        path.addLine(to: CGPoint(x: 39, y: 111.7))
    }

    private static func polygon(_ points: [(Double, Double)]) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }
}

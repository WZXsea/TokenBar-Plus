import SwiftUI
import TokenBarCore

struct QuotaGaugeSegment {
    let percent: Double
    let color: Color
}

struct QuotaPaceGauge: View {
    let segments: [QuotaGaugeSegment]
    let undatedPercent: Double
    let showsWeekly: Bool
    let sessionUsedPercent: Double?
    let expectedPercent: Double?
    let pointer: QuotaGaugePointer
    let mount: QuotaGaugeMount
    let outline: QuotaGaugeOutline
    let entrance: Date?

    @Environment(\.tokenBarSkin) private var skin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completedEntrance: Date?

    private static let canvasWidth: CGFloat = 144
    private static let center = CGPoint(x: 84, y: 84)
    private static let outerRadius: CGFloat = 45
    private static let innerRadius: CGFloat = 28
    private static let outerWidth: CGFloat = 8.8
    private static let innerWidth: CGFloat = 5.5
    private static let swallowRadius = outerRadius + 11.5
    private static let nibRadius = outerRadius + 6.8

    var body: some View {
        Group {
            if let entrance = self.entrance, !self.reduceMotion, self.completedEntrance != entrance,
               Date.now < entrance.addingTimeInterval(QuotaGaugeEntrance.duration)
            {
                TimelineView(QuotaGaugeEntranceSchedule(entrance: entrance)) { timeline in
                    self.canvas(frame: QuotaGaugeEntrance(entrance: entrance, date: timeline.date))
                }
                .task(id: entrance) {
                    // A finite timeline can omit its last frame. Swap in the static canvas at the deadline.
                    let end = entrance.addingTimeInterval(QuotaGaugeEntrance.duration)
                    try? await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow)))
                    guard !Task.isCancelled else { return }
                    self.completedEntrance = entrance
                }
            } else {
                self.canvas(frame: QuotaGaugeEntrance(elapsed: QuotaGaugeEntrance.duration))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var lineWidth: CGFloat {
        self.outline == .bold ? 1.55 : 0.95
    }

    private func canvas(frame: QuotaGaugeEntrance) -> some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / Self.canvasWidth
            context.drawLayer { layer in
                layer.translateBy(x: size.width / 2, y: size.height / 2)
                layer.scaleBy(x: scale, y: scale)
                layer.translateBy(x: -Self.center.x, y: -Self.center.y)
                self.drawRings(in: layer, progress: frame.ringProgress)
                if self.showsWeekly, let expected = self.expectedPercent, expected.isFinite {
                    let pace = min(100, max(0, expected)) * frame.pointerProgress
                    self.drawPointer(in: layer, pace: pace, frame: frame)
                }
            }
        }
    }

    private func drawRings(in context: GraphicsContext, progress: Double) {
        let outerWidth = self.skin.isClassic ? Self.outerWidth : self.skin.ringWidth
        let innerWidth = outerWidth * Self.innerWidth / Self.outerWidth
        let track = self.skin.isClassic ? Color.primary.opacity(0.10) : self.skin.track
        let dash: [CGFloat] = self.skin.usesSegmentedMeter ? [3, 2.5] : []
        if self.skin.chartStyle == .sonar {
            for radius: CGFloat in [16, 36, 53] {
                context.stroke(Self.circle(Self.center, radius: radius), with: .color(self.skin.grid), lineWidth: 0.9)
            }
        }
        if self.showsWeekly {
            context.stroke(Self.circle(Self.center, radius: Self.outerRadius), with: .color(track),
                           style: StrokeStyle(lineWidth: outerWidth, dash: dash))
            // Keep the measured total visible even before day-level observations are available.
            // Dated capsules start after the unsplit balance and keep their true angular lengths.
            if self.undatedPercent > 1e-9 {
                let total = min(100, self.undatedPercent + self.segments.reduce(0) { $0 + $1.percent })
                Self.strokeArc(in: context, radius: Self.outerRadius, start: 0, end: total * progress,
                               color: self.skin.weeklyQuotaColor.opacity(0.78), width: 2.6)
            }
            var start = self.undatedPercent
            for segment in self.segments where segment.percent.isFinite && segment.percent > 0 {
                let end = min(100, start + segment.percent)
                let startPosition = start * progress
                let length = (end - start) * progress
                switch QuotaGaugeCapsule(start: startPosition, length: length,
                                         radius: Self.outerRadius, width: outerWidth)
                {
                case let .arc(start, end):
                    Self.strokeArc(in: context, radius: Self.outerRadius, start: start, end: end,
                                   color: segment.color, width: outerWidth)
                case let .dot(position):
                    context.fill(Self.circle(Self.point(radius: Self.outerRadius, percent: position),
                                             radius: outerWidth / 2), with: .color(segment.color))
                case nil:
                    break
                }
                start = end
            }
        }

        if let used = self.sessionUsedPercent, used.isFinite {
            let color = self.skin.isClassic ? Self.sessionGreen : self.skin.sessionQuotaColor
            let length = min(100, max(0, used)) * progress
            let ring = Self.circle(Self.center, radius: Self.innerRadius)
            context.stroke(ring, with: .color(track), style: StrokeStyle(lineWidth: innerWidth, dash: dash))
            switch QuotaGaugeSessionArc(length: length, radius: Self.innerRadius, width: innerWidth) {
            case .full:
                context.stroke(ring, with: .color(color), lineWidth: innerWidth)
            case let .partial(end):
                Self.strokeArc(in: context, radius: Self.innerRadius, start: QuotaGaugeSessionArc.start,
                               end: end, color: color.opacity(min(1, length / 0.3)),
                               width: innerWidth)
            case nil:
                break
            }
        }
    }

    private func drawPointer(in context: GraphicsContext, pace: Double, frame: QuotaGaugeEntrance) {
        var sticker = context
        let anchor: CGPoint
        if self.mount == .orbit {
            let radius = self.pointer == .swallow ? Self.swallowRadius : Self.nibRadius
            anchor = Self.point(radius: radius, percent: pace)
            if self.pointer == .swallow {
                Self.strokeArc(in: context, radius: radius - 1.8, start: max(0, pace - 7.5),
                               end: min(99.98, pace - 2), color: self.sky.opacity(0.6), width: 1.8,
                               minimumSweep: 0.02)
                Self.strokeArc(in: context, radius: radius + 1.8, start: max(0, pace - 5),
                               end: min(99.98, pace - 2), color: self.paleSky.opacity(0.85), width: 1.4,
                               minimumSweep: 0.02)
            }
        } else {
            anchor = Self.center
        }
        sticker.translateBy(x: anchor.x, y: anchor.y)
        sticker.rotate(by: .degrees(pace * 3.6))

        if frame.pulseOpacity > 0 {
            switch (self.pointer, self.mount) {
            case (.swallow, _):
                Self.fillPulse(in: sticker, at: .zero, radius: 9, color: self.sky, frame: frame)
            case (.nib, .orbit):
                Self.fillPulse(in: sticker, at: CGPoint(x: 0, y: -6), radius: 8, color: self.mint, frame: frame)
            case (.nib, .center):
                Self.fillPulse(in: sticker, at: CGPoint(x: 0, y: -22), radius: 9, color: self.mint, frame: frame)
            }
        }

        switch (self.pointer, self.mount) {
        case (.swallow, .orbit): self.drawOrbitSwallow(in: sticker)
        case (.swallow, .center): self.drawCenterSwallow(in: sticker)
        case (.nib, .orbit): self.drawOrbitNib(in: sticker)
        case (.nib, .center): self.drawCenterNib(in: sticker)
        }
    }

    private func drawOrbitSwallow(in context: GraphicsContext) {
        let shape = Self.polygon([(9, 0), (-6, -6.5), (-3, 0), (-6, 6.5)])
        Self.knockOut(shape, in: context, width: 2.4)
        context.fill(Self.polygon([(9, 0), (-6, -6.5), (-3, 0)]), with: .color(self.sky))
        context.fill(Self.polygon([(9, 0), (-3, 0), (-6, 6.5)]), with: .color(self.blue))
        context.fill(Self.polygon([(5.5, -0.6), (-2.5, -4.2), (-1.2, -1.2)]), with: .color(self.glint))
        self.stroke(shape, in: context, width: self.lineWidth)
        let star = Self.polygon([
            (-9, -4.5), (-8.2, -2.2), (-6, -1.5), (-8.2, -0.8),
            (-9, 1.5), (-9.8, -0.8), (-12, -1.5), (-9.8, -2.2),
        ])
        context.fill(star, with: .color(self.yellow))
    }

    private func drawCenterSwallow(in context: GraphicsContext) {
        let scale: CGFloat = 1.35
        var bird = context
        bird.scaleBy(x: scale, y: scale)
        let shape = Self.polygon([(0, -22), (-7.5, -2), (0, -6.5), (7.5, -2)])
        Self.knockOut(shape, in: bird, width: 2.4)
        bird.fill(Self.polygon([(0, -22), (-7.5, -2), (0, -6.5)]), with: .color(self.sky))
        bird.fill(Self.polygon([(0, -22), (0, -6.5), (7.5, -2)]), with: .color(self.blue))
        bird.fill(Self.polygon([(-0.6, -18), (-4.8, -5), (-1.4, -7.5)]), with: .color(self.glint))
        self.stroke(shape, in: bird, width: self.lineWidth / scale)
        let pivot = Self.circle(.zero, radius: 2.2)
        bird.fill(pivot, with: .color(self.yellow))
        self.stroke(pivot, in: bird, width: self.lineWidth / scale)
    }

    private func drawOrbitNib(in context: GraphicsContext) {
        let shape = Self.polygon([(0, 0.5), (-6, -9), (-4, -14.5), (4, -14.5), (6, -9)])
        Self.knockOut(shape, in: context, width: 2.5)
        context.fill(Self.polygon([(0, 0.5), (-6, -9), (-4, -14.5), (0, -14.5)]), with: .color(self.mint))
        context.fill(Self.polygon([(0, 0.5), (0, -14.5), (4, -14.5), (6, -9)]), with: .color(self.teal))
        let collar = Path(roundedRect: CGRect(x: -4.3, y: -16.5, width: 8.6, height: 3.2),
                          cornerRadius: 1.4)
        context.fill(collar, with: .color(self.cream))
        self.stroke(collar, in: context, width: self.lineWidth)
        let outline = Self.polygon([(0, 0.5), (-6, -9), (-4, -13.3), (4, -13.3), (6, -9)])
        self.stroke(outline, in: context, width: self.lineWidth)
        self.drawNibDetails(in: context, slit: 0 ... 7.5, holeY: -8.2, holeRadius: 1.5, holeStroke: 0.75)
        let droplet = Self.circle(CGPoint(x: 0, y: 2.2), radius: 1.8)
        context.fill(droplet, with: .color(self.sky))
        self.stroke(droplet, in: context, width: 0.9)
    }

    private func drawCenterNib(in context: GraphicsContext) {
        let shape = Self.polygon([(0, -34), (-7, -16), (-4.5, -3), (4.5, -3), (7, -16)])
        Self.knockOut(shape, in: context, width: 2.5)
        context.fill(Self.polygon([(0, -34), (-7, -16), (-4.5, -3), (0, -3)]), with: .color(self.mint))
        context.fill(Self.polygon([(0, -34), (0, -3), (4.5, -3), (7, -16)]), with: .color(self.teal))
        self.stroke(shape, in: context, width: self.lineWidth)
        let collar = Path(roundedRect: CGRect(x: -5, y: -4, width: 10, height: 4.5),
                          cornerRadius: 1.8)
        context.fill(collar, with: .color(self.cream))
        self.stroke(collar, in: context, width: self.lineWidth)
        self.drawNibDetails(in: context, slit: 18 ... 33, holeY: -17, holeRadius: 2, holeStroke: 0.8)
    }

    private func drawNibDetails(in context: GraphicsContext, slit: ClosedRange<CGFloat>,
                                holeY: CGFloat, holeRadius: CGFloat, holeStroke: CGFloat)
    {
        let seam = Path { path in
            path.move(to: CGPoint(x: 0, y: -slit.lowerBound))
            path.addLine(to: CGPoint(x: 0, y: -slit.upperBound))
        }
        self.stroke(seam, in: context, width: self.lineWidth * 0.8)
        let hole = Self.circle(CGPoint(x: 0, y: holeY), radius: holeRadius)
        Self.knockOut(hole, in: context)
        self.stroke(hole, in: context, width: self.lineWidth * holeStroke)
    }

    private static func fillPulse(in context: GraphicsContext, at center: CGPoint, radius: CGFloat,
                                  color: Color, frame: QuotaGaugeEntrance)
    {
        context.fill(self.circle(center, radius: radius * frame.pulseScale),
                     with: .color(color.opacity(frame.pulseOpacity)))
    }

    private static func point(radius: CGFloat, percent: Double) -> CGPoint {
        let angle = (percent / 100 * 2 - 0.5) * .pi
        return CGPoint(x: self.center.x + radius * cos(angle), y: self.center.y + radius * sin(angle))
    }

    private static func strokeArc(in context: GraphicsContext, radius: CGFloat, start: Double, end: Double,
                                  color: Color, width: CGFloat, minimumSweep: Double = 0)
    {
        guard end - start > minimumSweep else { return }
        let path = Path { path in
            path.addArc(center: self.center, radius: radius, startAngle: .degrees(start * 3.6 - 90),
                        endAngle: .degrees(end * 3.6 - 90), clockwise: false)
        }
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }

    private static func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        let vertices = points.map { CGPoint(x: $0.0, y: $0.1) }
        return Path { path in
            path.addLines(vertices)
            path.closeSubpath()
        }
    }

    private static func circle(_ point: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                              width: radius * 2, height: radius * 2))
    }

    private func stroke(_ path: Path, in context: GraphicsContext, width: CGFloat) {
        context.stroke(path, with: .color(self.skin.primary),
                       style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }

    private static func knockOut(_ path: Path, in context: GraphicsContext, width: CGFloat? = nil) {
        // The canvas layer is isolated, so the knockout reveals the native menu material.
        var eraser = context
        eraser.blendMode = .destinationOut
        eraser.fill(path, with: .color(.black))
        if let width {
            eraser.stroke(path, with: .color(.black), style: StrokeStyle(lineWidth: width, lineJoin: .round))
        }
    }

    private var sky: Color { self.skin.isClassic ? Self.sky : self.skin.accent }
    private var paleSky: Color { self.skin.isClassic ? Self.paleSky : self.skin.accent.opacity(0.76) }
    private var blue: Color { self.skin.isClassic ? Self.blue : self.skin.line }
    private var glint: Color { self.skin.isClassic ? Self.glint : self.skin.onAccent.opacity(0.62) }
    private var yellow: Color { self.skin.isClassic ? Self.yellow : self.skin.warning }
    private var mint: Color { self.skin.isClassic ? Self.mint : self.skin.success }
    private var teal: Color { self.skin.isClassic ? Self.teal : self.skin.cache }
    private var cream: Color { self.skin.isClassic ? Self.cream : self.skin.badge }

    private static let sky = color(0x38BDF8)
    private static let paleSky = color(0xBAE6FD)
    private static let blue = color(0x0284C7)
    private static let glint = color(0xE0F2FE).opacity(0.85)
    private static let yellow = color(0xFACC15)
    private static let mint = color(0x2DD4BF)
    private static let teal = color(0x14B8A6)
    private static let cream = color(0xFDE68A)
    private static let sessionGreen = color(0x10B981)

    private static func color(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
              blue: Double(hex & 0xFF) / 255)
    }
}

enum QuotaGaugeCapsule: Equatable {
    case arc(start: Double, end: Double)
    case dot(position: Double)

    init?(start: Double, length: Double, radius: CGFloat, width: CGFloat) {
        guard length > 0.3 else { return nil }
        let circumference = 2 * .pi * Double(radius)
        let trim = (Double(width) / 2 + 2.8 / 2) / circumference * 100
        if length - 2 * trim > 0.25 {
            self = .arc(start: start + trim, end: start + length - trim)
        } else {
            self = .dot(position: start + length / 2)
        }
    }
}

enum QuotaGaugeSessionArc: Equatable {
    static let start = 1.5

    case partial(end: Double)
    case full

    init?(length: Double, radius: CGFloat, width: CGFloat) {
        guard length > 0 else { return nil }
        guard length < 100 else {
            self = .full
            return
        }
        // Reserve room for both rounded caps at full usage without flattening the final few percent.
        let caps = asin(Double(width / (2 * radius))) / .pi * 100
        self = .partial(end: Self.start + length * (1 - caps / 100))
    }
}

struct QuotaGaugeEntrance {
    static let duration: TimeInterval = 1.38
    private static let ringDuration: TimeInterval = 0.58
    private static let pointerStart: TimeInterval = 0.11
    private static let pointerEnd: TimeInterval = 0.8

    let elapsed: TimeInterval

    init(elapsed: TimeInterval) {
        self.elapsed = elapsed
    }

    init(entrance: Date, date: Date) {
        self.elapsed = date < entrance.addingTimeInterval(Self.duration)
            ? date.timeIntervalSince(entrance)
            : Self.duration
    }

    var ringProgress: Double {
        Self.easeOutCubic(self.elapsed / Self.ringDuration)
    }

    var pointerProgress: Double {
        let t = Self.clamp((self.elapsed - Self.pointerStart) / (Self.pointerEnd - Self.pointerStart)) - 1
        return 1 + 2.1 * t * t * t + 1.1 * t * t
    }

    var pulseOpacity: Double {
        guard self.elapsed >= Self.pointerEnd, self.elapsed < Self.duration else { return 0 }
        return 0.75 * (1 - self.pulseProgress)
    }

    var pulseScale: Double {
        0.75 + 0.9 * Self.easeOutCubic(self.pulseProgress)
    }

    private var pulseProgress: Double {
        (self.elapsed - Self.pointerEnd) / (Self.duration - Self.pointerEnd)
    }

    private static func easeOutCubic(_ progress: Double) -> Double {
        let remaining = 1 - self.clamp(progress)
        return 1 - remaining * remaining * remaining
    }

    private static func clamp(_ progress: Double) -> Double {
        min(1, max(0, progress))
    }
}

struct QuotaGaugeEntranceSchedule: TimelineSchedule {
    let entrance: Date

    func entries(from startDate: Date, mode: Mode) -> [Date] {
        let end = self.entrance.addingTimeInterval(QuotaGaugeEntrance.duration)
        guard startDate < end else { return [startDate] }
        let interval = mode == .lowFrequency ? 1.0 / 15 : 1.0 / 60
        let frameCount = Int(QuotaGaugeEntrance.duration / interval)
        let frames = (0 ... frameCount).map { self.entrance.addingTimeInterval(Double($0) * interval) }
        return [startDate] + frames.filter { $0 > startDate && $0 < end } + [end]
    }
}

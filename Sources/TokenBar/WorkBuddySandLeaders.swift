import SwiftUI

/// Both leaders share the glass's artwork coordinate system and the right-hand readouts' baselines.
struct WorkBuddySandLeaders: View {
    let anchors: WorkBuddyVisibleSand.Anchors
    let glassSize: CGSize
    let upperBaseline: CGFloat
    let lowerBaseline: CGFloat
    let menuOpenedAt: Date?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.tokenBarSkin) private var skin
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var began: Date?

    private static let lineDuration: TimeInterval = 0.49
    private static let entranceDuration = 2 * lineDuration

    var body: some View {
        Group {
            if let began, !self.reduceMotion, self.menuOpenedAt != nil {
                TimelineView(WorkBuddyLeaderSchedule(end: began.addingTimeInterval(Self.entranceDuration))) { timeline in
                    self.lines(elapsed: timeline.date.timeIntervalSince(began))
                }
            } else {
                self.lines(elapsed: Self.entranceDuration)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: self.menuOpenedAt) {
            guard self.menuOpenedAt != nil, !self.reduceMotion else { self.began = nil; return }
            self.began = .now
            do { try await Task.sleep(for: .seconds(Self.entranceDuration)) } catch { return }
            self.began = nil
        }
        .onDisappear { self.began = nil }
    }

    private func lines(elapsed: Double) -> some View {
        let light = self.scheme == .light
        let edgeOpacity = self.skin.isClassic ? 0.35 : 0.57
        let progress = elapsed / Self.lineDuration
        let lowerProgress = self.anchors.upper == nil ? progress : progress - 1
        return Canvas { context, size in
            let scale = min(self.glassSize.width / 104, self.glassSize.height / 128)
            let offset = CGPoint(x: (self.glassSize.width - 104 * scale) / 2,
                                 y: size.height - self.glassSize.height + (self.glassSize.height - 128 * scale) / 2)
            func draw(_ anchor: WorkBuddySandAnchor?, baseline: CGFloat, progress: Double) {
                guard let anchor, progress >= 0 else { return }
                let start = CGPoint(x: offset.x + anchor.point.x * scale, y: offset.y + anchor.point.y * scale)
                let bend = CGPoint(x: max(start.x + 16, self.glassSize.width * 0.8), y: baseline)
                let end = CGPoint(x: size.width - 1, y: baseline)
                // Give the short angled segment its own time before extending the underline.
                func segment(_ from: CGPoint, _ to: CGPoint, _ progress: Double) -> CGPoint {
                    let p = min(1, max(0, progress))
                    let eased = p * (2 - p)
                    return CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)
                }
                var path = Path()
                path.move(to: start)
                path.addLine(to: segment(start, bend, (progress - 0.06) / 0.28))
                if progress > 0.34 { path.addLine(to: segment(bend, end, (progress - 0.34) / 0.66)) }
                let r = anchor.radius * scale
                let marker = Path(ellipseIn: CGRect(x: start.x - r, y: start.y - r, width: 2*r, height: 2*r))
                if light {
                    let edge = GraphicsContext.Shading.color(.black.opacity(edgeOpacity))
                    context.stroke(path, with: edge, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    context.stroke(marker, with: edge, lineWidth: 0.9)
                }
                context.stroke(path, with: .color(.white), style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
                context.fill(marker, with: .color(.white))
            }
            draw(self.anchors.upper, baseline: self.upperBaseline, progress: progress)
            draw(self.anchors.lower, baseline: self.lowerBaseline, progress: lowerProgress)
        }
    }
}

private struct WorkBuddyLeaderSchedule: TimelineSchedule {
    let end: Date

    func entries(from startDate: Date, mode: Mode) -> [Date] {
        guard startDate < self.end else { return [] }
        let interval = mode == .lowFrequency ? 1.0 / 15 : 1.0 / 60
        let frameCount = Int(self.end.timeIntervalSince(startDate) / interval)
        let frames = (0 ... frameCount).map { startDate.addingTimeInterval(Double($0) * interval) }
        return frames.filter { $0 < self.end } + [self.end]
    }
}

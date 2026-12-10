import Foundation
import Testing
@testable import TokenBar

struct QuotaPaceGaugeTests {
    @Test("Weekly capsules leave room for round caps and collapse short segments to dots")
    func floatingCapsuleGeometry() {
        #expect(QuotaGaugeCapsule(start: 10, length: 0.3, radius: 45, width: 8.8) == nil)
        #expect(QuotaGaugeCapsule(start: 10, length: 2, radius: 45, width: 8.8) == .dot(position: 11))
        let capsule = QuotaGaugeCapsule(start: 10, length: 12, radius: 45, width: 8.8)
        guard case let .arc(start, end)? = capsule else {
            Issue.record("A 12-point segment should have a visible arc")
            return
        }
        let circumference = 2 * Double.pi * 45
        #expect(abs((start - 10) / 100 * circumference - 5.8) < 0.000_001)
        #expect(abs((22 - end) / 100 * circumference - 5.8) < 0.000_001)
    }

    @Test("Short-window capsule distinguishes low usage, near-full usage, and a full ring")
    func sessionArcEndpoints() {
        #expect(QuotaGaugeSessionArc(length: 0, radius: 28, width: 5.5) == nil)
        #expect(QuotaGaugeSessionArc(length: 100, radius: 28, width: 5.5) == .full)
        guard case let .partial(low)? = QuotaGaugeSessionArc(length: 4, radius: 28, width: 5.5),
              case let .partial(high)? = QuotaGaugeSessionArc(length: 97, radius: 28, width: 5.5),
              case let .partial(higher)? = QuotaGaugeSessionArc(length: 99, radius: 28, width: 5.5)
        else {
            Issue.record("Partial usage must retain individual arc endpoints")
            return
        }
        #expect(abs(low - 5.5) < 0.2)
        #expect(higher - high > 1.9)
        let remainingGap = 100 - (higher - QuotaGaugeSessionArc.start)
            - asin(5.5 / 56) / .pi * 100
        #expect(remainingGap > 0.9 && remainingGap < 1)
    }

    @Test("Rings settle before the pointer and one pulse fades to a static frame")
    func entranceStages() {
        let start = QuotaGaugeEntrance(elapsed: 0.10)
        #expect(start.ringProgress > 0 && start.pointerProgress == 0 && start.pulseOpacity == 0)
        let overshoot = QuotaGaugeEntrance(elapsed: 0.65)
        #expect(overshoot.ringProgress == 1 && overshoot.pointerProgress > 1 && overshoot.pulseOpacity == 0)
        let settle = QuotaGaugeEntrance(elapsed: 0.8)
        #expect(settle.pointerProgress == 1 && settle.pulseOpacity == 0.75 && settle.pulseScale == 0.75)
        let pulse = QuotaGaugeEntrance(elapsed: 1.2)
        #expect(pulse.pulseOpacity > 0 && pulse.pulseOpacity < 0.75)
        #expect(pulse.pulseScale > 0.75 && pulse.pulseScale < 1.65)
        let stopped = QuotaGaugeEntrance(elapsed: 2)
        #expect(stopped.ringProgress == 1 && stopped.pointerProgress == 1 && stopped.pulseOpacity == 0)
    }

    @Test("A menu entrance has no scheduled redraws after the end of its one pulse")
    func entranceScheduleEnds() throws {
        let entrance = Date(timeIntervalSince1970: 1_800_000_000)
        let schedule = QuotaGaugeEntranceSchedule(entrance: entrance)
        let end = entrance.addingTimeInterval(QuotaGaugeEntrance.duration)
        let open = entrance.addingTimeInterval(0.1)
        let frames = schedule.entries(from: open, mode: .normal)
        #expect(frames.first == open)
        let last = try #require(frames.last)
        #expect(last == end)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 })
        #expect(QuotaGaugeEntrance(entrance: entrance, date: last).pulseOpacity == 0)
        let late = end.addingTimeInterval(1)
        #expect(schedule.entries(from: late, mode: .normal) == [late])
    }
}

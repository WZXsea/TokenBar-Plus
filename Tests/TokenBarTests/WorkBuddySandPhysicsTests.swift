import CWorkBuddySand
import Testing

struct WorkBuddySandPhysicsTests {
    @Test("The first frame matches the native world, including full and empty chambers")
    func initialPacking() throws {
        for (upper, lower): (Int32, Int32) in [(0, 0), (0, 5390), (5390, 0), (2700, 2690)] {
            let count = upper + lower
            var initial = Array(repeating: WBSandGrain(), count: Int(count))
            let written = initial.withUnsafeMutableBufferPointer {
                WBSandStaticGrains(upper, lower, $0.baseAddress, count)
            }
            #expect(written == count)
            let world = try #require(WBSandCreate(upper, lower))
            defer { WBSandDestroy(world) }
            let actual = self.grains(world)
            #expect(actual.count == Int(count))
            #expect(actual.filter(\.isLower).count == Int(lower))
            #expect(zip(initial, actual).allSatisfy { a, b in
                a.x == b.x && a.y == b.y && a.radius == b.radius && a.id == b.id && a.isLower == b.isLower
            })
            #expect(!WBSandStep(world, 1 / 24))
        }
    }

    @Test("A single spent grain stays fully above the front cap before and after settling")
    func visibleSingleGrain() throws {
        for upper: Int32 in [0, 1] {
            let world = try #require(WBSandCreate(upper, 1 - upper))
            defer { WBSandDestroy(world) }
            if upper == 0 {
                let grain = try #require(self.grains(world).first)
                #expect(grain.y + grain.radius < 109.275)
                WBSandTap(world)
            } else {
                WBSandSetTargetLower(world, 1)
            }
            var active = true
            for _ in 0 ..< 100 where active { active = WBSandStep(world, 1 / 24) }
            #expect(!active)
            let grain = try #require(self.grains(world).first)
            #expect(grain.isLower)
            #expect(grain.y > 108)
            #expect(grain.y + grain.radius < 109.275)
        }
    }

    @Test("Both beds respond to a second tap after settling and to a rapid tap mid-hop")
    func repeatedTaps() throws {
        let world = try #require(WBSandCreate(420, 90))
        defer { WBSandDestroy(world) }
        WBSandTap(world)
        for _ in 0 ..< 32 { _ = WBSandStep(world, 1 / 24) }
        #expect(!WBSandStep(world, 1 / 24))

        let settled = self.grains(world)
        WBSandTap(world)
        #expect(WBSandStep(world, 2 / 24))
        let hopping = self.grains(world)
        WBSandTap(world)
        #expect(WBSandStep(world, 2 / 24))
        let turned = self.grains(world)
        #expect(turned.map(\.isLower) == settled.map(\.isLower))
        for lower in [false, true] {
            let bed = settled.indices.filter { settled[$0].isLower == lower }
            let lift = bed.reduce(Float.zero) { $0 + settled[$1].y - hopping[$1].y }
            let shift = bed.reduce(Float.zero) { $0 + hopping[$1].x - settled[$1].x }
            let reverse = bed.reduce(Float.zero) { $0 + turned[$1].x - hopping[$1].x }
            #expect(lift / Float(bed.count) > 0.3)
            #expect(shift * reverse < 0)
        }
    }

    @Test("Tapping a closed gate and admitting one grain preserve identities and quotas")
    func smallTransfer() throws {
        let world = try #require(WBSandCreate(420, 35))
        defer { WBSandDestroy(world) }
        let before = self.grains(world)
        WBSandTap(world)
        _ = WBSandStep(world, 1 / 24)
        let tapped = self.grains(world)
        #expect(tapped.filter(\.isLower).count == 35)
        #expect(zip(before, tapped).contains { $0.x != $1.x || $0.y != $1.y })
        WBSandSetTargetLower(world, 36)
        var crossedInFlight = false
        var active = true
        for _ in 0 ..< 100 where active {
            active = WBSandStep(world, 1 / 24)
            let sample = self.grains(world)
            crossedInFlight = crossedInFlight || sample.contains { $0.isLower && (65 ..< 92).contains($0.y) }
            #expect(sample.filter(\.isLower).count <= 36)
        }
        #expect(!active)
        #expect(crossedInFlight)
        let final = self.grains(world)
        #expect(final.filter(\.isLower).count == 36)
        #expect(final.map(\.id) == before.map(\.id))
        #expect(final.map(\.radius) == before.map(\.radius))
    }

    @Test("Interrupted and replaced transfers settle to the latest exact allocation")
    func interruptedTransfer() throws {
        let world = try #require(WBSandCreate(555, 0))
        defer { WBSandDestroy(world) }
        WBSandSetTargetLower(world, 40)
        _ = WBSandStep(world, 1 / 24)
        WBSandSetTargetLower(world, 500)
        WBSandSetTargetLower(world, 90)
        #expect(self.grains(world).filter(\.isLower).count < 90)
        #expect(WBSandStep(world, 1 / 24))
        WBSandSetTargetLower(world, 555)
        WBSandFinish(world)
        #expect(self.grains(world).allSatisfy { $0.isLower && $0.y > 64 })
        #expect(!WBSandStep(world, 1 / 24))
        WBSandSetTargetLower(world, 0)
        #expect(self.grains(world).allSatisfy { !$0.isLower && $0.y < 64 })
    }

    private func grains(_ world: OpaquePointer) -> [WBSandGrain] {
        let count = WBSandCopyGrains(world, nil, 0)
        var result = Array(repeating: WBSandGrain(), count: Int(count))
        _ = result.withUnsafeMutableBufferPointer {
            WBSandCopyGrains(world, $0.baseAddress, count)
        }
        return result
    }
}

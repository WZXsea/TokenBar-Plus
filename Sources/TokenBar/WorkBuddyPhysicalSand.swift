import CWorkBuddySand
import SwiftUI
import simd

struct WorkBuddyPhysicalSandSnapshot: Sendable {
    let image: CGImage
    let upperAnchor: WorkBuddySandAnchor?
    let lowerAnchor: WorkBuddySandAnchor?
    let upperCount: Int
    let lowerCount: Int
}

private struct SandQuantity: Equatable, Sendable {
    let upper: Int
    let lower: Int

    init(_ frame: WorkBuddyHourglassFrame) {
        let upper = frame.upper.isFinite ? max(0, frame.upper) : 0
        let lower = frame.lower.isFinite ? max(0, frame.lower) : 0
        let capacity = Int(WBSandCapacity)
        if upper + lower > 0 {
            var count = Int((upper / (upper + lower) * Double(capacity)).rounded())
            if upper > 0 { count = max(1, count) }
            if lower > 0 { count = min(capacity - 1, count) }
            self.upper = count
            self.lower = capacity - count
        } else {
            self.upper = 0
            self.lower = 0
        }
    }
}

private struct SandPaint: Equatable, Sendable {
    struct Layer: Equatable, Sendable {
        let end: Double
        let rgb: SIMD3<Float>
    }

    let layers: [Layer]
    let spent: SIMD3<Float>
    let spentOpacity: Float

    @MainActor init(_ sources: [WorkBuddySandSource], dark: Bool, partial: Bool) {
        self.spentOpacity = partial ? 0.64 : 1
        var env = EnvironmentValues()
        env.colorScheme = dark ? .dark : .light
        let valid = sources.filter { $0.fraction.isFinite && $0.fraction > 0 }
        let total = valid.reduce(0) { $0 + $1.fraction }
        // The first legend entry occupies the top layer. The bridge numbers grains from the neck up.
        var cumulative = 0.0
        let layers = valid.reversed().map { source in
            let color = source.color.resolve(in: env)
            cumulative += source.fraction
            return Layer(end: cumulative / total, rgb: 255 * SIMD3(color.red, color.green, color.blue))
        }
        self.layers = layers.isEmpty ? [Layer(end: 1, rgb: dark ? SIMD3(183,186,171) : SIMD3(155,154,140))] : layers
        let color = WorkBuddyHourglassArtwork.spentColor(dark: dark).resolve(in: env)
        self.spent = 255 * SIMD3(color.red, color.green, color.blue)
    }

    func upperColors(_ grains: [WBSandGrain]) -> [SIMD3<Float>] {
        let upperCount = grains.reduce(0) { $0 + ($1.isLower ? 0 : 1) }
        var rgb = Array(repeating: self.spent, count: grains.count)
        var rank = 0, layer = 0
        for grain in grains where !grain.isLower {
            let fraction = (Double(rank) + 0.5) / Double(upperCount)
            while layer + 1 < self.layers.count && fraction > self.layers[layer].end { layer += 1 }
            rgb[Int(grain.id)] = self.layers[layer].rgb
            rank += 1
        }
        return rgb
    }
}

private struct SandSetup: Equatable, Sendable {
    let quantity: SandQuantity
    let paint: SandPaint
}

@MainActor
final class WorkBuddyPhysicalSand: ObservableObject {
    @Published private(set) var snapshot: WorkBuddyPhysicalSandSnapshot?

    private static var stills: [(SandSetup, WorkBuddyPhysicalSandSnapshot)] = []
    private var setup: SandSetup?
    private var allowsMotion = false
    private var dark = false
    private var worker: SandWorker?
    private var animation: Task<Void, Never>?

    static func still(frame: WorkBuddyHourglassFrame, sources: [WorkBuddySandSource], dark: Bool) -> WorkBuddyPhysicalSandSnapshot {
        self.still(SandSetup(quantity: SandQuantity(frame), paint: SandPaint(sources, dark: dark, partial: frame.partial)))
    }

    private static func still(_ setup: SandSetup) -> WorkBuddyPhysicalSandSnapshot {
        if let hit = self.stills.first(where: { $0.0 == setup }) { return hit.1 }
        let counts = setup.quantity
        var grains = Array(repeating: WBSandGrain(), count: counts.upper + counts.lower)
        let n = WBSandStaticGrains(Int32(counts.upper), Int32(counts.lower), &grains, Int32(grains.count))
        precondition(Int(n) == grains.count)
        let result = SandRaster.draw(grains, upperColors: setup.paint.upperColors(grains), paint: setup.paint)
        self.stills.append((setup, result))
        if self.stills.count > 4 { self.stills.removeFirst() }
        return result
    }

    func activate(frame: WorkBuddyHourglassFrame, sources: [WorkBuddySandSource], dark: Bool, allowsMotion: Bool) {
        let next = SandSetup(quantity: SandQuantity(frame), paint: SandPaint(sources, dark: dark, partial: frame.partial))
        self.dark = dark
        guard next != self.setup || self.allowsMotion != allowsMotion || self.snapshot == nil else { return }
        if allowsMotion, self.allowsMotion, self.worker != nil, self.setup?.quantity == next.quantity {
            self.setup = next
            self.animate(from: next.quantity, to: next, tap: false)
            return
        }
        self.cancel()
        self.allowsMotion = allowsMotion
        self.setup = next
        self.snapshot = Self.still(next)
    }

    func tap() {
        guard self.allowsMotion, let setup, setup.quantity.upper + setup.quantity.lower > 0 else { return }
        self.animate(from: setup.quantity, to: setup, tap: true)
    }

    func transfer(to frame: WorkBuddyHourglassFrame, sources: [WorkBuddySandSource]) {
        let next = SandSetup(quantity: SandQuantity(frame), paint: SandPaint(sources, dark: self.dark, partial: frame.partial))
        guard self.allowsMotion, let previous = self.setup,
              previous.quantity.upper + previous.quantity.lower == next.quantity.upper + next.quantity.lower,
              next.quantity.lower > previous.quantity.lower else {
            self.activate(frame: frame, sources: sources, dark: self.dark, allowsMotion: self.allowsMotion)
            return
        }
        self.setup = next
        self.animate(from: previous.quantity, to: next, tap: false)
    }

    private func animate(from start: SandQuantity, to target: SandSetup, tap: Bool) {
        self.animation?.cancel()
        let worker = self.worker ?? SandWorker(start: start)
        self.worker = worker
        self.animation = Task { [weak self] in
            guard !Task.isCancelled, await worker.command(target, tap: tap) else { return }
            while !Task.isCancelled {
                let began = ContinuousClock.now
                guard let (frame, running) = await worker.frame(), !Task.isCancelled else { return }
                self?.snapshot = frame
                guard self != nil, running else { return }
                do { try await Task.sleep(until: began.advanced(by: .nanoseconds(41_666_667)), clock: .continuous) }
                catch { return }
            }
        }
    }

    /// Stop frame publication immediately and release the physics world on its actor.
    func cancel() {
        self.animation?.cancel()
        self.animation = nil
        if let worker = self.worker { Task { await worker.retire() } }
        self.worker = nil
        self.snapshot = nil
        self.allowsMotion = false
        self.setup = nil
    }

    deinit { self.animation?.cancel() }
}

/// This actor is the sole owner of a live world. No physics allocation or tick runs on the UI actor.
private actor SandWorker {
    private final class World {
        let pointer: OpaquePointer
        init?(_ counts: SandQuantity) {
            guard let ptr = WBSandCreate(Int32(counts.upper), Int32(counts.lower)) else { return nil }
            self.pointer = ptr
        }
        deinit { WBSandDestroy(self.pointer) }
    }

    let start: SandQuantity
    private var world: World?
    private var paint: SandPaint?
    private var upperColors = [SIMD3<Float>]()
    private var grains: [WBSandGrain]

    init(start: SandQuantity) {
        self.start = start
        self.grains = Array(repeating: WBSandGrain(), count: start.upper + start.lower)
    }

    func command(_ target: SandSetup, tap: Bool) -> Bool {
        guard !Task.isCancelled else { return false }
        if self.world == nil { self.world = World(self.start) }
        guard let world, !Task.isCancelled else { return false }
        WBSandSetTargetLower(world.pointer, Int32(target.quantity.lower))
        if tap { WBSandTap(world.pointer) }
        self.read(world)
        if self.paint != target.paint {
            self.paint = target.paint
            self.upperColors = target.paint.upperColors(self.grains)
        }
        return true
    }

    func retire() { self.world = nil }

    func frame() -> (WorkBuddyPhysicalSandSnapshot, Bool)? {
        guard let world, let paint, !Task.isCancelled else { return nil }
        let running = WBSandStep(world.pointer, 1.0 / 24)
        guard !Task.isCancelled else { return nil }
        self.read(world)
        if !running { self.upperColors = paint.upperColors(self.grains) }
        let image = SandRaster.draw(self.grains, upperColors: self.upperColors, paint: paint)
        return (image, running)
    }

    private func read(_ world: World) {
        let n = WBSandCopyGrains(world.pointer, &self.grains, Int32(self.grains.count))
        precondition(Int(n) == self.grains.count)
    }
}

/// Each subpixel grain contributes its area and mineral colour to its four nearest pixels.
/// Dense beds become opaque while single grains in flight keep their individual footprints.
private enum SandRaster {
    static let width = 208
    static let height = 256
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static func draw(_ grains: [WBSandGrain], upperColors: [SIMD3<Float>], paint: SandPaint) -> WorkBuddyPhysicalSandSnapshot {
        let w = self.width, h = self.height
        var field = [SIMD4<Float>](repeating: .zero, count: w*h)
        var occupancy = [UInt8](repeating: 0, count: 104*128)
        var upperCount = 0
        var top = h-1, bottom = 0
        for grain in grains {
            let x = grain.x * 2 - 0.5, y = grain.y * 2 - 0.5
            let ix = Int(x), iy = Int(y)
            guard ix >= 0, iy >= 0, ix+1 < w, iy+1 < h else { continue }
            let dx = x - Float(ix), dy = y - Float(iy)
            let index = iy*w+ix
            let area = .pi * 4 * grain.radius * grain.radius
            let seed = UInt32(truncatingIfNeeded: grain.id) &* 747_796_405 &+ 2_891_336_453
            let mineral = Float((seed ^ (seed >> 16)) & 255) / 255 * 54 - 27
            let rgb = (grain.isLower ? paint.spent : upperColors[Int(grain.id)]) + mineral
            let pigment = SIMD4(rgb, 1) * area
            field[index] += pigment * ((1-dx)*(1-dy))
            field[index+1] += pigment * (dx*(1-dy))
            field[index+w] += pigment * ((1-dx)*dy)
            field[index+w+1] += pigment * (dx*dy)
            let cell = Int(grain.y)*104 + Int(grain.x)
            occupancy[cell] &+= 1
            if !grain.isLower { upperCount += 1 }
            top = min(top, iy)
            bottom = max(bottom, iy+1)
        }

        var pixels = [UInt8](repeating: 0, count: w*h*4)
        if top <= bottom {
            for y in top...bottom {
                for x in 0..<w {
                    let i = y*w+x
                    let sample = field[i]
                    guard sample.w > 0 else { continue }
                    let alpha = min(1, sample.w * 1.42) * (y >= 128 ? paint.spentOpacity : 1)
                    let above = y > 0 ? field[i-w].w : 0
                    let rim = min(11, max(-10, (sample.w-above)*12))
                    let lit = SIMD3(sample.x, sample.y, sample.z) / sample.w + rim
                    let color = simd_clamp(lit, .zero, SIMD3(repeating: 255)) * alpha
                    pixels[i*4] = UInt8(clamping: Int(color.x))
                    pixels[i*4+1] = UInt8(clamping: Int(color.y))
                    pixels[i*4+2] = UInt8(clamping: Int(color.z))
                    pixels[i*4+3] = UInt8(alpha*255)
                }
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: w*4, space: self.colorSpace,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return WorkBuddyPhysicalSandSnapshot(image: image,
                                             upperAnchor: self.anchor(occupancy, rows: 18...60),
                                             lowerAnchor: self.anchor(occupancy, rows: 69...109, visibleBottom: 109.2),
                                             upperCount: upperCount, lowerCount: grains.count-upperCount)
    }

    /// Erode the actual packed-grain mask, so the entire marker fits even after a bed shifts.
    private static func anchor(_ occupancy: [UInt8], rows: ClosedRange<Int>, visibleBottom: Double? = nil) -> WorkBuddySandAnchor? {
        var cells = 0, sumY = 0
        for y in rows {
            for x in 18...86 where occupancy[y*104+x] >= 2 {
                cells += 1
                sumY += y
            }
        }
        guard cells > 0 else { return nil }
        let idealY = Double(sumY)/Double(cells)
        for radius in [2.6, 1.9, 1.3, 1.0, 0.65] {
            let range = Int(ceil(radius))
            let clearanceSquared = (radius+0.5)*(radius+0.5)
            var bestDistance = Double.infinity
            var best: CGPoint?
            let firstY = Int(ceil(Double(rows.lowerBound) + radius - 0.5))
            let lastY = Int(floor((visibleBottom ?? Double(rows.upperBound + 1)) - radius - 0.5))
            for y in firstY...lastY {
                for x in 20...84 where occupancy[y*104+x] >= 2 {
                    let dx = Double(x)-56, dy = Double(y)-idealY
                    let distance = dx*dx + dy*dy
                    guard distance < bestDistance else { continue }
                    var fits = true
                    for dy in -range...range {
                        for dx in -range...range where Double(dx*dx+dy*dy) <= clearanceSquared {
                            if occupancy[(y+dy)*104+x+dx] < 2 { fits = false; break }
                        }
                        if !fits { break }
                    }
                    if fits {
                        bestDistance = distance
                        best = CGPoint(x: Double(x)+0.5, y: Double(y)+0.5)
                    }
                }
            }
            if let best { return WorkBuddySandAnchor(point: best, radius: radius) }
        }
        return nil
    }
}

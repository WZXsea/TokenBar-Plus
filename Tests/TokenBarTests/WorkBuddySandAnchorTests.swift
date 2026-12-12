import CoreGraphics
import Testing
@testable import TokenBar

@MainActor
struct WorkBuddySandAnchorTests {
    @Test("White leader markers point into the rasterized piles at typical and extreme balances")
    func containedMarkers() throws {
        for fraction in [0.08, 0.5, 0.9422] {
            let snapshot = WorkBuddyPhysicalSand.still(frame: .init(upper: fraction, lower: 1 - fraction),
                                                      sources: [], dark: true)
            let upper = try #require(snapshot.upperAnchor)
            let lower = try #require(snapshot.lowerAnchor)
            #expect(upper.point.y < 62 && lower.point.y > 66)
            #expect(lower.point.y + lower.radius <= 109.3)
            for anchor in [upper, lower] {
                #expect(abs(anchor.point.x - 52) + anchor.radius < WorkBuddyHourglassArtwork.halfWidth(at: anchor.point.y))
                let image = snapshot.image
                let pixels = CGRect(x: (anchor.point.x - 1) * CGFloat(image.width) / 104,
                                    y: (anchor.point.y - 1) * CGFloat(image.height) / 128,
                                    width: 2 * CGFloat(image.width) / 104, height: 2 * CGFloat(image.height) / 128)
                let crop = try #require(image.cropping(to: pixels))
                var alpha: UInt8 = 0
                try withUnsafeMutableBytes(of: &alpha) { pointer in
                    let context = try #require(CGContext(data: pointer.baseAddress, width: 1, height: 1,
                                                         bitsPerComponent: 8, bytesPerRow: 1,
                                                         space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)))
                    context.interpolationQuality = .high
                    context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                #expect(alpha > 60)
            }
        }
    }

    @Test("An empty chamber has no leader marker")
    func emptyChambers() {
        let empty = WorkBuddyPhysicalSand.still(frame: .init(upper: 0, lower: 0), sources: [], dark: false)
        #expect(empty.upperAnchor == nil && empty.lowerAnchor == nil)
        let full = WorkBuddyPhysicalSand.still(frame: .init(upper: 1, lower: 0), sources: [], dark: false)
        #expect(full.upperAnchor != nil && full.lowerAnchor == nil)
    }
}

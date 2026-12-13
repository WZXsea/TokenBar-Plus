import CoreGraphics
import Testing
@testable import TokenBar

struct MenuPopPlacementTests {
    private let screen = CGRect(x: 0, y: 20, width: 1000, height: 760)
    private let source = CGRect(x: 470, y: 780, width: 60, height: 24)
    private let menuSize = CGSize(width: 200, height: 300)

    @Test func centersBelowSourceWithAnchorAtClick() throws {
        let placement = try #require(MenuPopPlacement(source: source, clickX: 525, visibleFrame: screen, menuSize: menuSize))

        #expect(placement.frame == CGRect(x: 400, y: 478, width: 200, height: 300))
        #expect(placement.anchorX == 0.625)
        #expect(CGPoint(x: placement.frame.minX + placement.frame.width * placement.anchorX,
                        y: placement.frame.maxY) == CGPoint(x: 525, y: source.minY - 2))
    }

    @Test(arguments: [nil, 469, 531] as [CGFloat?])
    func usesSourceCenterWhenClickIsMissingOrOutside(clickX: CGFloat?) throws {
        let placement = try #require(MenuPopPlacement(source: source, clickX: clickX, visibleFrame: screen, menuSize: menuSize))

        #expect(placement.anchorX == 0.5)
    }

    @Test func clampsLeftAndRightEdgesAndKeepsWidth() throws {
        let left = try #require(MenuPopPlacement(source: CGRect(x: 0, y: 780, width: 35, height: 24),
                                                  clickX: 1, visibleFrame: screen, menuSize: menuSize))
        let right = try #require(MenuPopPlacement(source: CGRect(x: 965, y: 780, width: 35, height: 24),
                                                   clickX: 999, visibleFrame: screen, menuSize: menuSize))

        #expect(left.frame.minX == screen.minX + 6)
        #expect(right.frame.maxX == screen.maxX - 6)
        #expect(left.frame.width == menuSize.width)
        #expect(right.frame.width == menuSize.width)
        #expect(left.anchorX == 0)
        #expect(right.anchorX == 1)
    }

    @Test func capsTopAtVisibleFrameOnNegativeOriginScreen() throws {
        let offsetScreen = CGRect(x: -1600, y: -900, width: 1600, height: 820)
        let offsetSource = CGRect(x: -900, y: -65, width: 40, height: 30)
        let placement = try #require(MenuPopPlacement(source: offsetSource, clickX: -895,
                                                       visibleFrame: offsetScreen, menuSize: menuSize))

        #expect(placement.frame == CGRect(x: -980, y: -382, width: 200, height: 300))
        #expect(placement.anchorX == 0.425)
    }

    @Test func capsHeightAtBottomInsetWithTopFixed() throws {
        let lowerSource = CGRect(x: 470, y: 750, width: 60, height: 24)
        let placement = try #require(MenuPopPlacement(source: lowerSource, clickX: nil, visibleFrame: screen,
                                                       menuSize: CGSize(width: 200, height: 2000)))

        #expect(placement.frame.minY == screen.minY + 6)
        #expect(placement.frame.maxY == lowerSource.minY - 2)
        #expect(placement.frame.width == menuSize.width)
    }

    @Test func offscreenButtonUsesTheCurrentDisplayAndPointer() {
        let hidden = CGRect(x: 0, y: -11, width: 260, height: 22)
        let click = CGPoint(x: 910, y: 788)
        let clicked = MenuPopPlacement.sourceFrame(hidden, mouse: click, visibleFrame: screen)
        #expect(clicked.midX == click.x)
        #expect(clicked.minY == screen.maxY)
        #expect(MenuPopPlacement.sourceFrame(hidden, mouse: nil, visibleFrame: screen).maxX == screen.maxX)
        #expect(MenuPopPlacement.sourceFrame(source, mouse: nil, visibleFrame: screen) == source)
    }

    @Test(arguments: [CGSize.zero, CGSize(width: -1, height: 100), CGSize(width: 100, height: -1),
                      CGSize(width: 991, height: 100), CGSize(width: CGFloat.infinity, height: 30),
                      CGSize(width: 30, height: CGFloat.nan)])
    func rejectsInvalidMenuSize(size: CGSize) {
        #expect(MenuPopPlacement(source: source, clickX: nil, visibleFrame: screen, menuSize: size) == nil)
    }

    @Test func rejectsInvalidCoordinatesAndInsufficientHeight() {
        let negativeWidthSource = CGRect(x: 480, y: 780, width: -40, height: 24)
        let insufficientHeightSource = CGRect(x: 480, y: 26, width: 40, height: 24)
        #expect(MenuPopPlacement(source: negativeWidthSource, clickX: nil, visibleFrame: screen, menuSize: menuSize) == nil)
        #expect(MenuPopPlacement(source: insufficientHeightSource, clickX: nil, visibleFrame: screen, menuSize: menuSize) == nil)
        #expect(MenuPopPlacement(source: source, clickX: nil, visibleFrame: .infinite, menuSize: menuSize) == nil)
        #expect(MenuPopPlacement(source: source, clickX: CGFloat.nan, visibleFrame: screen, menuSize: menuSize) == nil)
    }
}

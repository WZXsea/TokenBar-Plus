import CoreGraphics

struct MenuPopPlacement: Equatable {
    // popUp(positioning:at:in:) aligns the content, not the outer menu edge.
    static let contentInset: CGFloat = 5
    let frame: CGRect
    let anchorX: CGFloat
    var menuOrigin: CGPoint { CGPoint(x: self.frame.minX, y: self.frame.maxY - Self.contentInset) }

    /// Some status items have a temporary offscreen window during the first
    /// activation, or when opened from Settings on a different display.
    static func sourceFrame(_ button: CGRect, mouse: CGPoint?, visibleFrame: CGRect) -> CGRect {
        if button.maxX > visibleFrame.minX, button.minX < visibleFrame.maxX,
           abs(button.minY - visibleFrame.maxY) <= max(48, button.height) {
            return button
        }
        let x = mouse?.x ?? (visibleFrame.maxX - button.width / 2)
        return CGRect(x: x - button.width / 2, y: visibleFrame.maxY,
                      width: button.width, height: button.height)
    }

    init?(source: CGRect, clickX: CGFloat?, visibleFrame: CGRect, menuSize: CGSize) {
        let coordinates = [source.minX, source.maxX, source.minY, source.maxY,
                           visibleFrame.minX, visibleFrame.maxX, visibleFrame.minY, visibleFrame.maxY,
                           clickX ?? source.midX]
        guard !source.isInfinite, !visibleFrame.isInfinite,
              coordinates.allSatisfy(\.isFinite),
              source.size.width.isFinite, source.size.width > 0,
              source.size.height.isFinite, source.size.height > 0,
              visibleFrame.size.width.isFinite, visibleFrame.size.width > 0,
              visibleFrame.size.height.isFinite, visibleFrame.size.height > 0,
              menuSize.width.isFinite, menuSize.width > 0,
              menuSize.height.isFinite, menuSize.height > 0 else { return nil }

        let left = visibleFrame.minX + 6
        let right = visibleFrame.maxX - 6
        let bottom = visibleFrame.minY + 6
        let top = min(source.minY, visibleFrame.maxY) - 2
        let height = min(menuSize.height, top - bottom)
        guard menuSize.width <= right - left, height > 0 else { return nil }

        let x = min(max(source.midX - menuSize.width / 2, left), right - menuSize.width)
        let targetX = clickX.flatMap { (source.minX...source.maxX).contains($0) ? $0 : nil } ?? source.midX
        frame = CGRect(x: x, y: top - height, width: menuSize.width, height: height)
        anchorX = min(max((targetX - x) / menuSize.width, 0), 1)
    }
}

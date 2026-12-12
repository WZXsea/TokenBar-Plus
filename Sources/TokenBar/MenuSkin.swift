import AppKit
import SwiftUI
import TokenBarCore

/// AppKit remains responsible for tracking, submenu placement, keyboard
/// equivalents, window shadow and scrolling. Animate only our own layers.
@MainActor
final class MenuEntrance {
    static let animationKey = "TokenBar.menuEntrance"
    private var shown = Set<ObjectIdentifier>()
    private var start: CFTimeInterval?
    private var enabled = false
    private var scheduled = false
    private var generation = 0
    private weak var activeMenu: TokenBarMenu?

    func begin() {
        self.generation &+= 1
        self.activeMenu = nil
        self.scheduled = false
        self.shown.removeAll(keepingCapacity: true)
        self.start = nil
        self.enabled = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func end() {
        self.enabled = false
        self.activeMenu = nil
        self.scheduled = false
        self.start = nil
        self.shown.removeAll(keepingCapacity: true)
    }

    /// On a cold open SwiftUI can spend longer than the entire animation just
    /// mounting charts. Start rows together in AppKit's menu tracking loop.
    func schedule(in menu: TokenBarMenu) {
        guard self.enabled, !self.scheduled else { return }
        self.scheduled = true
        self.activeMenu = menu
        let generation = self.generation
        RunLoop.main.perform(inModes: [.eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let menu = self.activeMenu, self.enabled, self.generation == generation else { return }
                let rows = menu.items.filter { !$0.isHidden }.compactMap(\.view)
                for (index, view) in rows.enumerated() { self.show(view, index: index) }
                if self.shown.isEmpty { self.scheduled = false }
            }
        }
    }

    func show(_ view: NSView, index: Int) {
        guard self.enabled, view.window != nil, self.shown.insert(ObjectIdentifier(view)).inserted else { return }
        let now = CACurrentMediaTime()
        if let start = self.start, now - start > 0.22 { return }
        self.start = self.start ?? now
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.24
        opacity.toValue = 1
        let offset = CABasicAnimation(keyPath: "transform.translation.y")
        offset.fromValue = view.isFlipped ? -7 : 7
        offset.toValue = 0
        let entry = CAAnimationGroup()
        entry.animations = [opacity, offset]
        entry.duration = 0.185
        entry.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.77, 0.27, 1)
        entry.beginTime = layer.convertTime(now, from: nil) + Double(min(7, max(0, index))) * 0.006
        entry.fillMode = .backwards
        layer.add(entry, forKey: Self.animationKey)
    }
}

@MainActor
protocol TokenBarSkinRow: AnyObject {
    func applySkin(_ skin: TokenBarSkinStyle)
}

extension RequestDetailMenuView: TokenBarSkinRow {}

extension NSView {
    @MainActor
    func tokenBarMenuAttachmentChanged() {
        guard self.window != nil else {
            self.layer?.removeAnimation(forKey: MenuEntrance.animationKey)
            return
        }
        guard let item = self.enclosingMenuItem, let menu = item.menu as? TokenBarMenu else { return }
        menu.entrance.schedule(in: menu)
    }
}

extension TokenBarSkinStyle {
    @MainActor
    func drawMenuBase(in bounds: NSRect, selected: Bool = false, insetY: CGFloat = 1) {
        if !self.isClassic {
            NSColor(self.background).setFill()
            bounds.fill()
        } else if self.glassOpacity > 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            NSColor(self.background).withAlphaComponent(reduced ? 1 : self.glassOpacity).setFill()
            bounds.fill()
        }
        if selected {
            (self.isClassic ? NSColor.selectedContentBackgroundColor : NSColor(self.selected)).setFill()
            let radius = self.isClassic ? 5 : self.controlRadius
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: insetY), xRadius: radius, yRadius: radius).fill()
        }
    }
}

/// Custom-drawn menu titles stay attached to the original NSMenuItem. Its
/// title, key equivalent, action and submenu are still the source of truth.
@MainActor
final class SkinMenuLabel: NSView, TokenMenuHighlighting, TokenBarSkinRow {
    enum Role { case action, heading, rule }
    private let role: Role
    var isRule: Bool { self.role == .rule }
    private var skin: TokenBarSkinStyle
    private var highlighted = false
    private weak var item: NSMenuItem?

    init(item: NSMenuItem, role: Role, width: CGFloat, skin: TokenBarSkinStyle) {
        self.role = role
        self.item = item
        self.skin = skin
        let height: CGFloat = switch role {
        case .action: 26
        case .heading: 22
        case .rule: 7
        }
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        self.autoresizingMask = [.width]
        self.setAccessibilityElement(role != .rule)
        self.setAccessibilityRole(role == .heading ? .staticText : .menuItem)
        self.setAccessibilityLabel(item.title)
        self.setAccessibilityEnabled(item.isEnabled)
        if role == .action, item.action != nil, !item.hasSubmenu {
            self.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(self.choose)))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var allowsVibrancy: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        self.tokenBarMenuAttachmentChanged()
    }

    func setMenuHighlighted(_ highlighted: Bool) {
        self.highlighted = highlighted
        self.needsDisplay = true
    }

    func applySkin(_ skin: TokenBarSkinStyle) {
        self.skin = skin
        self.refreshLabel()
    }

    func refreshLabel() {
        self.setAccessibilityLabel(self.item?.title)
        self.setAccessibilityEnabled(self.item?.isEnabled == true)
        self.needsDisplay = true
    }

    @objc private func choose() {
        guard let item = self.item, item.isEnabled, let action = item.action, !item.hasSubmenu else { return }
        let target = item.target
        item.menu?.cancelTracking()
        NSApp.sendAction(action, to: target, from: item)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let item = self.item, item.isEnabled else { return false }
        if item.hasSubmenu { return item.accessibilityPerformPress() }
        guard item.action != nil else { return false }
        self.choose()
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let item = self.item, item.isEnabled, item.hasSubmenu else { return false }
        return item.accessibilityPerformShowMenu()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item = self.item else { return }
        let style = self.skin
        let active = self.highlighted && item.isEnabled
        style.drawMenuBase(in: self.bounds, selected: active)
        if self.role == .rule {
            let rect = self.bounds.insetBy(dx: 13, dy: 3)
            NSColor(style.divider).setFill()
            if style.usesUnderline {
                let line = NSBezierPath()
                line.move(to: NSPoint(x: rect.minX, y: rect.midY))
                line.line(to: NSPoint(x: rect.maxX, y: rect.midY))
                line.setLineDash([3, 2], count: 2, phase: 0)
                NSColor(style.divider).setStroke()
                line.stroke()
            } else {
                rect.fill()
            }
            return
        }
        let isHeader = self.role == .heading
        let color = NSColor(active ? style.onSelected : (item.isEnabled || isHeader ? style.primary : style.secondary))
        let secondary = NSColor(active ? style.onSelected : style.secondary)
        let font = NSFont.systemFont(ofSize: isHeader ? 12 : 13, weight: isHeader ? .semibold : .regular)
        let symbol = item.hasSubmenu ? "chevron.right" : ""
        let leading: CGFloat = item.image == nil ? 16 : 36
        let right = item.keyEquivalent.isEmpty ? "" : "⌘" + item.keyEquivalent.uppercased()
        let caption = right as NSString
        let label = item.title as NSString
        let textAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let keyAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: secondary]
        let y = floor((self.bounds.height - label.size(withAttributes: textAttributes).height) / 2)
        label.draw(at: NSPoint(x: leading, y: y), withAttributes: textAttributes)
        let keyWidth = caption.size(withAttributes: keyAttributes).width
        caption.draw(at: NSPoint(x: self.bounds.width - keyWidth - 16, y: y), withAttributes: keyAttributes)
        let icon = item.hasSubmenu ? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) : item.image
        if let icon {
            let size: CGFloat = item.hasSubmenu ? 9 : 13
            let rect = NSRect(x: item.hasSubmenu ? self.bounds.width - 24 : 16,
                              y: (self.bounds.height - size) / 2, width: size, height: size)
            let tint = NSImage.SymbolConfiguration(paletteColors: [item.hasSubmenu ? secondary : color])
            icon.withSymbolConfiguration(tint)?.draw(in: rect)
        }
    }
}

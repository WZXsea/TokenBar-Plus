import AppKit
import QuartzCore
import SwiftUI

/// AppKit owns the tracking window. Animate a single short-lived surface made
/// from our own menu rows, then let the original NSMenu take over unchanged.
@MainActor
final class MenuPopPresenter {
    static let animationKey = "TokenBar.menuPop"
    static let duration: CFTimeInterval = 0.20
    private(set) var previewWindow: NSPanel?
    private(set) var previewLayer: CALayer?
    private var pending: ((Bool) -> Void)?
    private var eventMonitor: Any?
    private var trigger: NSEvent?
    private weak var menu: NSMenu?
    private var generation = 0

    var isPresenting: Bool { self.pending != nil }

    /// Reading NSMenu.size forces a second layout of every chart before the
    /// opening frame. Our custom rows already have fixed, resolved heights.
    static func size(of menu: NSMenu) -> CGSize {
        let height = menu.items.lazy.filter { !$0.isHidden }.reduce(2 * MenuPopPlacement.contentInset) { total, item in
            total + (item.view?.frame.height ?? (item.isSeparatorItem ? 7 : item.isSectionHeader ? 22 : 26))
        }
        return CGSize(width: menu.minimumWidth, height: height)
    }

    /// Window coordinates are not flipped. Zoom around a fixed point on the
    /// top edge, including when the actual menu has been clamped to a screen.
    static func animation() -> CAAnimationGroup {
        let zoom = CABasicAnimation(keyPath: "transform.scale")
        zoom.fromValue = 0.22
        zoom.toValue = 1
        zoom.duration = Self.duration
        zoom.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.75, 0.27, 1)
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = 0.32
        opacity.toValue = 1
        opacity.duration = Self.duration * 0.55
        opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)
        let group = CAAnimationGroup()
        group.animations = [zoom, opacity]
        group.duration = Self.duration
        // Keep beginTime relative to the first committed frame. Rendering a
        // cold SwiftUI chart must not consume part of the animation.
        return group
    }

    func present(
        menu: NSMenu,
        placement: MenuPopPlacement,
        source: CGRect,
        clicks: MenuPointerActivity = MenuPointerActivity(),
        skin: TokenBarSkinStyle,
        completion: @escaping (Bool) -> Void)
    {
        self.cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            completion(true)
            return
        }
        let window = MenuPopWindow(contentRect: placement.frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        window.setFrame(placement.frame, display: false)
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.hasShadow = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        window.collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: skin.isDark ? .darkAqua : .aqua)
        window.setAccessibilityElement(false)
        let size = placement.frame.size
        let bounds = CGRect(origin: .zero, size: size)
        let canvas = NSView(frame: bounds)
        canvas.wantsLayer = true
        window.contentView = canvas
        guard let layer = canvas.layer,
              let image = self.render(menu: menu, in: canvas, skin: skin) else {
            window.close()
            completion(true)
            return
        }

        let sheet = CALayer()
        sheet.bounds = bounds
        sheet.anchorPoint = CGPoint(x: placement.anchorX, y: 1)
        sheet.position = CGPoint(x: placement.anchorX * size.width, y: size.height)
        sheet.contentsScale = window.backingScaleFactor
        sheet.contents = image
        sheet.cornerRadius = min(skin.cornerRadius, 16)
        sheet.cornerCurve = .continuous
        sheet.masksToBounds = true
        sheet.borderWidth = 1 / window.backingScaleFactor
        sheet.borderColor = NSColor(skin.border).cgColor
        layer.addSublayer(sheet)
        self.previewWindow = window
        self.previewLayer = sheet
        self.menu = menu
        self.pending = completion
        let generation = self.generation
        self.eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged, .keyDown]
        ) { [weak self] event in
            guard let self, self.isPresenting else { return event }
            return self.handle(event, source: source)
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            // AppKit tracks a menu in a nested run loop. Enter that loop
            // outside a main-queue job so live data and shortcuts keep moving.
            RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.finish(open: self.trigger != nil || clicks == MenuPointerActivity())
                }
            }
        }
        sheet.add(Self.animation(), forKey: Self.animationKey)
        window.orderFrontRegardless()
        CATransaction.commit()
    }

    /// Do not enter NSMenu's nested tracking loop from an event monitor.
    /// If the user acts before the last frame, put that input at the head of
    /// the menu's queue once its own views are on screen.
    private func handle(_ event: NSEvent, source: CGRect) -> NSEvent? {
        let keyboard = event.type == .keyDown
        if keyboard && event.keyCode == 53 {
            self.cancel()
            return nil
        }
        let dragging = event.type == .leftMouseDragged || event.type == .rightMouseDragged
        if !keyboard && !dragging && event.window !== self.previewWindow {
            self.cancel()
            return source.contains(NSEvent.mouseLocation) ? nil : event
        }
        guard self.trigger == nil else { return nil }
        self.trigger = event
        let generation = self.generation
        RunLoop.main.perform(inModes: [.default, .eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.finish(open: true)
            }
        }
        return nil
    }

    func trackingBegan() {
        guard self.previewWindow != nil else { return }
        let generation = self.generation
        RunLoop.main.perform(inModes: [.eventTracking]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.forwardTrigger()
                self.dismiss()
            }
        }
    }

    private func forwardTrigger() {
        guard let event = self.trigger else { return }
        if event.type == .keyDown {
            NSApp.postEvent(event, atStart: true)
            return
        }
        guard let target = self.menu?.items.first?.view?.window else { return }
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        if let input = NSEvent.mouseEvent(
            with: event.type, location: target.convertPoint(fromScreen: point), modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: target.windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: event.clickCount, pressure: event.pressure)
        {
            NSApp.postEvent(input, atStart: true)
        }
    }

    func cancel() {
        self.generation &+= 1
        self.finish(open: false)
        self.dismiss()
    }

    private func finish(open: Bool) {
        guard let pending = self.pending else { return }
        self.pending = nil
        if let eventMonitor = self.eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        self.eventMonitor = nil
        pending(open)
        if self.pending == nil { self.dismiss() }
    }

    private func dismiss() {
        self.previewWindow?.orderOut(nil)
        self.previewWindow?.close()
        self.previewWindow = nil
        self.previewLayer = nil
        self.trigger = nil
        self.menu = nil
    }

    /// Capture only our own current views, before the menu starts tracking.
    /// No screen capture, desktop access or cross-opening cache is involved.
    private func render(menu: NSMenu, in canvas: NSView, skin: TokenBarSkinStyle) -> CGImage? {
        let rows = NSView(frame: canvas.bounds)
        rows.wantsLayer = true
        rows.layer?.backgroundColor = NSColor(skin.background).cgColor
        canvas.addSubview(rows)
        defer { rows.removeFromSuperview() }
        let width = rows.bounds.width
        var top = rows.bounds.maxY - MenuPopPlacement.contentInset
        for item in menu.items where !item.isHidden {
            // NSMenu can already own the original row before its window opens.
            // Mount the same SwiftUI content in a separate disposable host.
            let view: NSView
            if let host = item.view as? NSHostingView<AnyView> {
                let copy = NSHostingView(rootView: host.rootView)
                copy.sizingOptions = []
                copy.setFrameSize(host.frame.size)
                view = copy
            } else if let row = item.view as? TokenMenuRowView {
                view = row.menuPreview()
            } else if let row = item.view as? PersistentMenuActionRowView {
                view = row.menuPreview()
            } else {
                let rule = item.isSeparatorItem || (item.view as? SkinMenuLabel)?.isRule == true
                let role: SkinMenuLabel.Role = rule ? .rule : item.isSectionHeader ? .heading : .action
                view = SkinMenuLabel(item: item, role: role, width: width, skin: skin)
            }
            top -= view.frame.height
            view.setFrameOrigin(CGPoint(x: 0, y: top))
            rows.addSubview(view)
            if top <= 0 { break }
        }
        rows.layoutSubtreeIfNeeded()
        guard let image = rows.bitmapImageRepForCachingDisplay(in: rows.bounds) else { return nil }
        rows.cacheDisplay(in: rows.bounds, to: image)
        return image.cgImage
    }
}

/// Detect a second click in another app without observing its events.
struct MenuPointerActivity: Equatable, Sendable {
    let left = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
    let right = CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
    let other = CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
}

private final class MenuPopWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

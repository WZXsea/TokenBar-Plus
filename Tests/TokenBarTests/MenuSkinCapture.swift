#if DEBUG
import AppKit
import TokenBarCore
@testable import TokenBar

/// Explicit developer-only visual run. Capture only the test menu with its
/// synthetic fixture, never the desktop or a window belonging to another app.
@MainActor
final class MenuSkinCapture: NSObject {
    let menu: NSMenu
    let destination: URL
    var attachedAt: CFTimeInterval?
    var animatedRows = 0
    private var sampleCount = 0
    private var sampleOpacity: Float = 1
    private var sampleDisplacement: CGFloat = 0
    private var attempts = 0
    var result: Int32 = -1
    private var clock: Timer?
    private var started: CFTimeInterval?

    init(menu: NSMenu, destination: URL) {
        self.menu = menu
        self.destination = destination
    }

    func capture(at point: NSPoint) {
        let timer = Timer(timeInterval: 0.03, target: self, selector: #selector(self.tick), userInfo: nil, repeats: true)
        self.clock = timer
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .common)
        defer {
            timer.invalidate()
            self.clock?.invalidate()
            self.clock = nil
        }
        self.menu.popUp(positioning: nil, at: point, in: nil)
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        self.started = self.started ?? now
        if now - (self.started ?? now) > 8 {
            self.menu.cancelTracking()
            return
        }
        let rows = self.menu.items.filter { !$0.isHidden }.compactMap(\.view)
        guard let window = rows.first?.window, window.windowNumber > 0, window.isVisible else { return }
        let active = rows.filter { $0.layer?.animation(forKey: MenuEntrance.animationKey) != nil }.count
        self.animatedRows = max(self.animatedRows, active)
        for row in rows {
            guard let layer = row.layer,
                  layer.animation(forKey: MenuEntrance.animationKey) != nil,
                  let visible = layer.presentation() else { continue }
            self.sampleCount += 1
            self.sampleOpacity = min(self.sampleOpacity, visible.opacity)
            self.sampleDisplacement = max(self.sampleDisplacement, abs(visible.transform.m42))
        }
        guard let time = self.attachedAt else {
            self.attachedAt = now
            return
        }
        guard now - time >= 0.50 + Double(self.attempts) * 0.32 else { return }
        self.attempts += 1
        self.clock?.invalidate()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", self.destination.path]
        do {
            try process.run()
            process.waitUntilExit()
            self.result = process.terminationStatus
            if self.result == 0 && !self.hasVisiblePixels {
                self.result = -2
                if self.attempts < 3 {
                    let retry = Timer(timeInterval: 0.32, target: self, selector: #selector(self.tick), userInfo: nil, repeats: true)
                    self.clock = retry
                    RunLoop.main.add(retry, forMode: .eventTracking)
                    return
                }
            }
            print("Menu capture completed. Rows \(rows.count), animated \(self.animatedRows), size \(window.frame.size), exit \(self.result)")
            print("Presentation samples \(self.sampleCount), minimum opacity \(self.sampleOpacity), maximum displacement \(self.sampleDisplacement) pt")
        } catch {
            print("Menu capture failed \(error)")
        }
        self.menu.cancelTracking()
    }

    private var hasVisiblePixels: Bool {
        guard let data = try? Data(contentsOf: self.destination),
              let image = NSBitmapImageRep(data: data) else { return false }
        let center = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)
        return (center?.alphaComponent ?? 0) > 0
    }
}
#endif

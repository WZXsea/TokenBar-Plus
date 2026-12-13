#if DEBUG
import AppKit
@testable import TokenBar

/// Opt-in native test with synthetic data. Read only the animation and the
/// test menu's own window, never the desktop or another application's content.
@MainActor
final class MenuSkinCapture: NSObject {
    private let controller: TokenBarStatusItemController
    private let destination: URL
    private var openedAt: CFTimeInterval?
    private var started: CFTimeInterval = 0
    private var attempts = 0
    private var capturing = false
    private(set) var result: Int32 = -1
    private(set) var smallestScale: CGFloat = 1
    private(set) var anchorError: CGFloat = 0
    private(set) var previewFrame: CGRect?
    private(set) var finalFrame: CGRect?
    private(set) var mainQueueActive = false
    private var samples: [[Double]] = []
    private var preview: CGImage?

    init(controller: TokenBarStatusItemController, destination: URL) {
        self.controller = controller
        self.destination = destination
    }

    func capture(on screen: NSScreen) async throws {
        let visible = screen.visibleFrame
        let source = CGRect(x: visible.midX - 80, y: visible.maxY, width: 160, height: 24)
        let timer = Timer(timeInterval: 1.0 / 120, target: self, selector: #selector(self.tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .eventTracking)
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate() }
        self.started = CACurrentMediaTime()
        if ProcessInfo.processInfo.environment["TOKENBAR_TEST_STATUS_BUTTON"] == "1" {
            self.controller.presentDashboard()
        } else {
            self.controller.presentMenuForTesting(source: source, clickX: source.midX + 54, visibleFrame: visible)
        }
        while self.controller.popupActiveForTesting {
            try await Task.sleep(for: .milliseconds(10))
        }
        if let preview {
            let data = NSBitmapImageRep(cgImage: preview).representation(using: .png, properties: [:])
            try data?.write(to: self.destination.deletingPathExtension().appendingPathExtension("opening.png"))
        }
        let data = try JSONSerialization.data(withJSONObject: self.samples)
        try data.write(to: self.destination.deletingPathExtension().appendingPathExtension("motion.json"))
        print("Menu preview \(String(describing: self.previewFrame)), native \(String(describing: self.finalFrame)), exit \(self.result)")
        print("Visible samples \(self.samples.count), minimum scale \(self.smallestScale), maximum anchor drift \(self.anchorError) pt")
        print("Main queue during tracking", self.mainQueueActive)
    }

    @objc private func tick() {
        guard !self.capturing else { return }
        let now = CACurrentMediaTime()
        let pop = self.controller.menuPopForTesting
        let menu = self.controller.rootMenuForTesting()
        if now - self.started > 8 {
            pop.cancel()
            menu.cancelTrackingWithoutAnimation()
            return
        }
        if let window = pop.previewWindow, let layer = pop.previewLayer, let visible = layer.presentation() {
            self.previewFrame = window.frame
            self.smallestScale = min(self.smallestScale, visible.transform.m11)
            let x = visible.frame.minX + visible.frame.width * layer.anchorPoint.x
            self.anchorError = max(self.anchorError, abs(x - layer.position.x), abs(visible.frame.maxY - layer.position.y))
            self.samples.append([now - self.started, visible.transform.m11, Double(visible.opacity), layer.anchorPoint.x])
            if self.preview == nil, let contents = layer.contents {
                self.preview = (contents as! CGImage)
            }
            return
        }
        guard let window = menu.items.first?.view?.window, window.windowNumber > 0, window.isVisible else { return }
        self.finalFrame = window.frame
        guard let time = self.openedAt else {
            self.openedAt = now
            DispatchQueue.main.async { [weak self] in self?.mainQueueActive = true }
            return
        }
        guard now - time >= 0.4 + Double(self.attempts) * 0.3 else { return }
        self.attempts += 1
        self.capturing = true
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", self.destination.path]
        do {
            try process.run()
            process.waitUntilExit()
            self.result = process.terminationStatus
            if self.result == 0 && !self.hasVisiblePixels {
                self.result = -2
                if self.attempts < 3 { self.capturing = false; return }
            }
        } catch {
            print("Menu capture failed \(error)")
        }
        menu.cancelTrackingWithoutAnimation()
    }

    private var hasVisiblePixels: Bool {
        guard let data = try? Data(contentsOf: self.destination),
              let image = NSBitmapImageRep(data: data) else { return false }
        let center = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)
        return (center?.alphaComponent ?? 0) > 0
    }
}
#endif

import AppKit
import SwiftUI
import TokenBarCore

@MainActor
final class SettingsWindowController: NSWindowController {
    private let loginItem: LoginItemController

    init(
        settings: TokenBarSettings = .shared,
        softwareUpdates: SoftwareUpdateController? = nil,
        loginItem: LoginItemController = .shared,
        memoryTelemetry: MemoryTelemetryController? = nil,
        activitySync: ActivitySyncController? = nil,
        syncNow: @escaping () -> Void = {},
        testResetAnimation: @escaping () -> Void = {},
        pricingStore: ModelPricingStore = .shared,
        priceQuoteService: (any ModelPriceQuoting)? = nil,
        observedPricingModels: [ObservedPricingModel] = [],
        initialPage: SettingsPage = .general,
        onReturnToApp: (() -> Void)? = nil)
    {
        self.loginItem = loginItem
        let hostingController = NSHostingController(
            rootView: TokenBarSettingsView(
                settings: settings,
                softwareUpdates: softwareUpdates,
                loginItem: loginItem,
                memoryTelemetry: memoryTelemetry,
                activitySync: activitySync,
                syncNow: syncNow,
                testResetAnimation: testResetAnimation,
                pricingStore: pricingStore,
                priceQuoteService: priceQuoteService,
                observedPricingModels: observedPricingModels,
                initialPage: initialPage,
                onReturnToApp: onReturnToApp))
        let window = NSWindow(contentViewController: hostingController)
        window.title = "TokenBar 设置"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentMinSize = NSSize(width: 610, height: 426)
        let screenFrame = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame
        window.setContentSize(NSSize(
            width: min(860, max(610, (screenFrame?.width ?? 900) - 36)),
            height: min(650, max(426, (screenFrame?.height ?? 700) - 56))))
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        guard let window = self.window else { return }
        self.loginItem.refresh()

        let isOpening = !window.isVisible
        let animate = isOpening && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if isOpening {
            window.center()
            window.alphaValue = animate ? 0 : 1
        }
        let restingFrame = window.frame
        if animate {
            window.setFrame(restingFrame.offsetBy(dx: 0, dy: -8), display: false)
        }
        self.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.19
                window.animator().setFrame(restingFrame, display: true)
                window.animator().alphaValue = 1
            }
        }
    }
}

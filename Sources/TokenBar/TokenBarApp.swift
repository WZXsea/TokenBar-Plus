import SwiftUI
import TokenBarCore

@main
struct TokenBarApp: App {
    @NSApplicationDelegateAdaptor(TokenBarAppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            TokenBarSettingsView(
                settings: .shared,
                softwareUpdates: self.appDelegate.softwareUpdates,
                memoryTelemetry: self.appDelegate.memoryTelemetryController,
                activitySync: self.appDelegate.activitySyncController,
                syncNow: {
                    Task { @MainActor in
                        await self.appDelegate.refreshActivity()
                    }
                },
                testResetAnimation: {
                    self.appDelegate.testResetAnimation()
                },
                pricingStore: self.appDelegate.modelPricingStore,
                priceQuoteService: self.appDelegate.modelPriceQuoteService,
                observedPricingModels: self.appDelegate.observedPricingModels,
                onReturnToApp: { self.appDelegate.presentDashboard() })
        }
    }
}

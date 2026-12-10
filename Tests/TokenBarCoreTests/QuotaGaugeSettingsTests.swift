import Foundation
import Testing
@testable import TokenBarCore

@MainActor
struct QuotaGaugeSettingsTests {
    @Test("loads the default appearance for existing installations and unknown values")
    func loadsDefaultAppearance() throws {
        let suiteName = "QuotaGaugeSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefix = "TokenBar.settings"

        let existing = TokenBarSettings(defaults: defaults, keyPrefix: prefix)
        #expect(existing.quotaGaugePointer == .swallow)
        #expect(existing.quotaGaugeMount == .orbit)
        #expect(existing.quotaGaugeOutline == .bold)

        defaults.set("unknown", forKey: "\(prefix).quotaGaugePointer")
        defaults.set("unknown", forKey: "\(prefix).quotaGaugeMount")
        defaults.set("unknown", forKey: "\(prefix).quotaGaugeOutline")

        let reloaded = TokenBarSettings(defaults: defaults, keyPrefix: prefix)
        #expect(reloaded.quotaGaugePointer == .swallow)
        #expect(reloaded.quotaGaugeMount == .orbit)
        #expect(reloaded.quotaGaugeOutline == .bold)
    }

    @Test("persists all choices and restores the default appearance")
    func persistsAndResetsAppearance() throws {
        let suiteName = "QuotaGaugeSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = TokenBarSettings(defaults: defaults)
        settings.quotaGaugePointer = .nib
        settings.quotaGaugeMount = .center
        settings.quotaGaugeOutline = .fine

        let reloaded = TokenBarSettings(defaults: defaults)
        #expect(reloaded.quotaGaugePointer == .nib)
        #expect(reloaded.quotaGaugeMount == .center)
        #expect(reloaded.quotaGaugeOutline == .fine)

        reloaded.resetToDefaults()
        let reset = TokenBarSettings(defaults: defaults)
        #expect(reset.quotaGaugePointer == .swallow)
        #expect(reset.quotaGaugeMount == .orbit)
        #expect(reset.quotaGaugeOutline == .bold)
    }
}

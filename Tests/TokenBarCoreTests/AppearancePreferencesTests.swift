import Foundation
import Testing
@testable import TokenBarCore

@MainActor
struct AppearancePreferencesTests {
    @Test("Fresh profiles choose graphite, upgraded profiles retain classic glass and their existing accent")
    func migrationIsStableAcrossLaunches() throws {
        let suite = "TokenBarThemeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("pink", forKey: "old.theme")
        defaults.set("local", forKey: "old.statisticsTimeZone")
        defaults.set(["activity", "today", "speed"], forKey: "old.dashboardSectionOrder")
        defaults.set(["memory"], forKey: "noAccent.hiddenDashboardSections")
        for _ in 0..<2 {
            let fresh = TokenBarSettings(defaults: defaults, keyPrefix: "fresh")
            let old = TokenBarSettings(defaults: defaults, keyPrefix: "old")
            let noAccent = TokenBarSettings(defaults: defaults, keyPrefix: "noAccent")
            #expect(fresh.appearance.skin == .graphite)
            #expect(old.appearance.skin == .glass)
            #expect(noAccent.appearance.skin == .glass)
            #expect(old.theme == .pink)
            #expect(old.statisticsTimeZone == .local)
            #expect(old.dashboardSectionOrder.first == .activity)
        }
    }

    @Test("Manual and system-selected skins, textures and density persist independently of display and sync")
    func roundTrip() throws {
        let suite = "TokenBarThemeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TokenBarSettings(defaults: defaults)
        settings.theme = .purple
        settings.showsClaude = false
        settings.statisticsTimeZone = .local
        settings.setDashboardSection(.weeklyReset, isVisible: false)
        settings.appearance.skin = .swiss
        settings.appearance.followsSystem = true
        settings.appearance.select(.paper, isDark: false)
        settings.appearance.select(.amber, isDark: true)
        settings.appearance.textureEnabled = false
        settings.appearance.compact = true
        settings.appearance.glassOpacity = 0.47

        let other = TokenBarSettings(defaults: defaults)
        #expect(other.appearance == settings.appearance)
        #expect(other.appearance.resolvedID(isDark: true) == .amber)
        #expect(other.appearance.resolvedID(isDark: false) == .paper)
        other.appearance.followsSystem = false
        #expect(other.appearance.resolvedID(isDark: true) == .swiss)
        for id in TokenBarSkinID.allCases {
            other.appearance.select(id, isDark: false)
            #expect(TokenBarSettings(defaults: defaults).appearance.skin == id)
            #expect(other.theme == .purple)
        }
        other.resetAppearance()
        let reloaded = TokenBarSettings(defaults: defaults)
        #expect(reloaded.appearance == TokenBarAppearancePreferences())
        #expect(reloaded.theme == .system)
        #expect(reloaded.syncDeviceID == settings.syncDeviceID)
        #expect(!reloaded.showsClaude)
        #expect(!reloaded.isDashboardSectionVisible(.weeklyReset))
        #expect(reloaded.statisticsTimeZone == .local)
    }

    @Test("Missing or invalid fields are isolated, newer unsupported schemas fall back safely")
    func partialAndUnknownData() throws {
        let json = #"{"version":1,"skin":"typo","darkSkin":"vfd","lightSkin":false,"compact":true,"glassOpacity":15}"#
        var value = try JSONDecoder().decode(TokenBarAppearancePreferences.self, from: Data(json.utf8))
        #expect(value.skin == .graphite)
        #expect(value.darkSkin == .vfd)
        #expect(value.lightSkin == .paper)
        #expect(value.compact)
        #expect(value.glassOpacity == 1)
        value.glassOpacity = .nan
        #expect(value.glassOpacity == 0)
        value.glassOpacity = -0.2
        #expect(value.glassOpacity == 0)
        let unknown = Data(#"{"version":3,"skin":"swiss"}"#.utf8)
        let fallback = try JSONDecoder().decode(TokenBarAppearancePreferences.self, from: unknown)
        #expect(fallback == TokenBarAppearancePreferences())
    }

    @Test("11 distinct built-ins ship with legible text and validated geometry, palette and chart parameters")
    func catalog() throws {
        let definitions = TokenBarSkinDefinition.builtIns
        #expect(definitions.count == 11)
        #expect(Set(definitions.keys) == Set(TokenBarSkinID.allCases))
        #expect(Set(definitions.values.map(\.name)).count == 11)
        #expect(Set(definitions.values.map(\.englishName)).count == 11)
        #expect(TokenBarSkinID.allCases.filter(\.supportsTransparency) == [.glass])
        #expect(TokenBarSkinID.paper.definition?.colors["background"] == "#F7F4EC")
        #expect(TokenBarSkinID.amber.definition?.colors["accent"] == "#FFCE5A")
        for theme in definitions.values {
            #expect(Set(theme.series).count == theme.series.count)
            for surface in ["background", "surface"] {
                let background = try Self.luminance(#require(theme.colors[surface]))
                for token in ["primary", "secondary", "accent", "speed", "badge", "warning", "danger", "success"] {
                    let foreground = try Self.luminance(#require(theme.colors[token]))
                    let ratio = (max(background, foreground) + 0.05) / (min(background, foreground) + 0.05)
                    #expect(ratio >= 4.5, "\(theme.id.rawValue) \(token) on \(surface)")
                }
            }
        }
        let url = try #require(Bundle.module.url(forResource: "TokenBarSkins", withExtension: "json"))
        let data = try Data(contentsOf: url)
        var mixed = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        mixed[1]["version"] = 99
        mixed[2]["controlRadius"] = -12
        mixed[3]["series"] = ["#FFFFXX", "#FFFFFF", "#111111", "#121212"]
        mixed.append(["id": "future"])
        let accepted = TokenBarSkinDefinition.catalog(from: try JSONSerialization.data(withJSONObject: mixed))
        #expect(accepted.count == definitions.count - 3)
        #expect(accepted[.glass] != nil)
        #expect(accepted[.amber] != nil)
    }

    private static func luminance(_ hex: String) throws -> Double {
        let rgb = try #require(UInt32(hex.dropFirst(), radix: 16))
        let channels = [16, 8, 0].map { shift -> Double in
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
    }
}

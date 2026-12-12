import AppKit
import SwiftUI
import Testing
import TokenBarCore
@testable import TokenBar

@Suite(.serialized)
@MainActor
struct MenuSkinTests {
    private struct NoCredentials: ActivitySyncCredentialStoring {
        func loadToken() throws -> String? { nil }
        func saveToken(_ token: String?) throws {}
    }

    @Test("Selecting all eleven skins leaves dashboard hosts, the activity date and native menus in place")
    func selectionPreservesDashboard() async throws {
        _ = NSApplication.shared
        let domain = "TokenBarMenuSkinTests." + UUID().uuidString
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = TokenBarSettings(defaults: defaults)
        settings.monitorsCodexMemory = false
        settings.showsWorkBuddy = true
        settings.showsAntigravity = true
        settings.appearance.skin = .glass
        let model = DashboardModel(quotaService: DemoQuotaProvider(),
                                   additionalQuotaServices: [DemoAntigravityQuotaProvider(), DemoWorkBuddyQuotaProvider()],
                                   activityService: DemoActivityProvider(), cache: nil)
        await model.start()
        defer { model.stop() }
        let controller = TokenBarStatusItemController(
            model: model, settings: settings,
            memoryTelemetry: MemoryTelemetryController(
                paths: MemoryTelemetryPaths(directoryURL: directory),
                configurationService: CodexMemoryConfigurationService(configurationURL: directory.appendingPathComponent("config.toml"))),
            activitySync: ActivitySyncController(settings: settings, credentials: NoCredentials()),
            showSettings: {}, requestDetailService: DemoRequestDetailProvider(),
            unreadTasks: DesktopUnreadTaskMonitor(environment: ["HOME": directory.path, "CODEX_HOME": directory.path]),
            pricingStore: ModelPricingStore(fileURL: directory.appendingPathComponent("prices.json")))
        defer { controller.tearDown() }
        controller.selectScopeForTesting(.antigravity)
        let root = controller.rootMenuForTesting()
        let date = try #require(model.activitySnapshot?.days.dropLast().last?.date)
        controller.selectActivityDateForTesting(date)
        let order = controller.visibleDashboardSectionsForTesting()
        let items = root.items.map(ObjectIdentifier.init)
        let detail = controller.activitySessionMenuForTesting()
        let filters = controller.filtersForTesting
        filters.speedScope = .all
        filters.range = .week
        filters.selectedID = date
        filters.hiddenModels = ["hidden-example"]
        let hosts = root.items.compactMap { item in
            item.identifier?.rawValue.hasPrefix("dashboard.") == true ? item.view : nil
        }
        #expect(!hosts.isEmpty)
        #expect(detail != nil)
        #expect(controller.activityDetailShowsSessionMenuOnHoverForTesting())
        for id in TokenBarSkinID.allCases.reversed() {
            settings.appearance.skin = id
            await Task.yield()
            #expect(model.scope == .antigravity)
            #expect(controller.filtersForTesting === filters)
            #expect(controller.selectedSessionDateForTesting() == date)
            #expect(controller.activitySessionMenuForTesting() === detail)
            #expect(controller.visibleDashboardSectionsForTesting() == order)
            #expect(root.items.map(ObjectIdentifier.init) == items)
            #expect(hosts.allSatisfy { view in root.items.contains { $0.view === view } })
            #expect(root.items.contains { $0.keyEquivalent == "," })
            #expect(root.items.contains { $0.keyEquivalent == "q" })
        }
        controller.rebuildRootMenuForTesting()
        #expect(controller.filtersForTesting === filters)
        #expect(controller.filtersForTesting.speedScope == .all)
        #expect(controller.filtersForTesting.range == .week)
        #expect(controller.filtersForTesting.selectedID == date)
        #expect(controller.filtersForTesting.hiddenModels == ["hidden-example"])
        controller.selectScopeForTesting(.codex)
        #expect(controller.filtersForTesting !== filters)
        #expect(controller.filtersForTesting.speedScope == .main)
        controller.selectScopeForTesting(.antigravity)
        #expect(controller.filtersForTesting === filters)
        filters.range = .month
        filters.speedScope = .main
        filters.hiddenModels = []
        if let path = ProcessInfo.processInfo.environment["TOKENBAR_TEST_MENU_PNG"],
           let screen = NSScreen.main {
            let env = ProcessInfo.processInfo.environment
            settings.appearance.skin = env["TOKENBAR_DEMO_SKIN"].flatMap(TokenBarSkinID.init(rawValue:)) ?? .graphite
            settings.appearance.compact = env["TOKENBAR_DEMO_COMPACT"] == "1"
            model.scope = env["TOKENBAR_DEMO_SCOPE"].flatMap(DashboardScope.init(rawValue:)) ?? .codex
            await Task.yield()
            let capture = MenuSkinCapture(menu: root, destination: URL(fileURLWithPath: path))
            capture.capture(at: NSPoint(x: screen.visibleFrame.midX - 192, y: screen.visibleFrame.maxY - 12))
            #expect(capture.result == 0)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                #expect(capture.animatedRows > 0)
            }
        }
    }

    @Test("Filter state belongs to a platform and switching dimensions clears only dependent choices")
    func scopedFilters() {
        let store = DashboardFilterStore()
        let codex = store[.codex]
        codex.speedScope = .subagents
        codex.speedModel = "sample"
        codex.range = .week
        codex.selectedID = "2026-12-11"
        codex.hiddenModels = ["sample"]
        store[.workbuddy].speedScope = .all
        #expect(store[.codex].speedModel == "sample")
        #expect(store[.codex].speedScope == .subagents)
        #expect(store[.codex].selectedID == "2026-12-11")
        store[.codex].range = .month
        #expect(codex.selectedID == nil)
        #expect(codex.speedModel == "sample")
        #expect(codex.hiddenModels == ["sample"])
        codex.speedScope = .all
        #expect(codex.speedModel == nil)
    }

    @Test("Asynchronous empty-state labels refresh their title and enabled state")
    func asynchronousMenuLabel() {
        _ = NSApplication.shared
        let item = NSMenuItem(title: "正在加载", action: nil, keyEquivalent: "")
        let label = SkinMenuLabel(item: item, role: .action, width: 384, skin: .classic)
        item.title = "当日暂无会话"
        item.isEnabled = false
        label.refreshLabel()
        #expect(label.accessibilityLabel() == item.title)
        #expect(!label.isAccessibilityEnabled())
        #expect(!label.accessibilityPerformPress())
    }

    @Test("Colour schemes, compact mode, accent and chart strategies resolve independently")
    func resolvePresentation() {
        for id in TokenBarSkinID.allCases {
            let light = TokenBarSkinStyle(id: id, systemDark: false)
            let dark = TokenBarSkinStyle(id: id, systemDark: true)
            #expect(light.isDark == (id.isDark ?? false))
            #expect(dark.isDark == (id.isDark ?? true))
            #expect(light.id == id)
            #expect(light.isClassic == id.supportsTransparency)
            #expect(light.series.count >= 4)
            #expect(light.seriesColor(light.series.count) == light.seriesColor(0))
            var preferences = TokenBarAppearancePreferences(skin: id)
            preferences.compact = true
            preferences.textureEnabled = false
            let adjusted = TokenBarSkinStyle(id: id, systemDark: true, preferences: preferences)
            #expect(adjusted.texture == "none")
            #expect(adjusted.compact)
        }
        #expect(TokenBarSkinStyle(id: .paper, systemDark: true).usesUnderline)
        #expect(TokenBarSkinStyle(id: .amber, systemDark: false).usesSegmentedMeter)
        #expect(TokenBarSkinStyle(id: .cyber, systemDark: false).chartStyle == .prism)
        #expect(TokenBarSkinStyle(id: .abyss, systemDark: false).chartStyle == .sonar)
    }

    @Test("All ten solid surfaces mask light and dark backgrounds, including at Retina scale")
    func opaqueBackgrounds() throws {
        _ = NSApplication.shared
        for id in TokenBarSkinID.allCases where !id.supportsTransparency {
            let skin = TokenBarSkinStyle(id: id, systemDark: true)
            func render(_ underlay: Color) throws -> Data {
                let content = TokenBarSkinBackdrop(skin: skin)
                    .frame(width: 168, height: 112)
                    .background(underlay)
                    .tokenBarSkin(skin)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                let cgImage = try #require(renderer.cgImage)
                #expect(cgImage.width == 336 && cgImage.height == 224)
                return try #require(cgImage.dataProvider?.data) as Data
            }
            let black = try render(.black)
            let white = try render(.white)
            #expect(black == white, "\(id.rawValue) leaked its background")
        }
    }

    @Test("Menu layers enter once per opening and respect the system motion preference")
    func menuEntrance() throws {
        _ = NSApplication.shared
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 384, height: 40))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let entrance = MenuEntrance()
        entrance.begin()
        entrance.show(view, index: 0)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(view.layer?.animation(forKey: MenuEntrance.animationKey) == nil)
            return
        }
        let animation = try #require(view.layer?.animation(forKey: MenuEntrance.animationKey))
        #expect((0.15...0.25).contains(animation.duration))
        view.layer?.removeAnimation(forKey: MenuEntrance.animationKey)
        entrance.show(view, index: 2)
        #expect(view.layer?.animation(forKey: MenuEntrance.animationKey) == nil)
        entrance.end()
        entrance.begin()
        entrance.show(view, index: 0)
        #expect(view.layer?.animation(forKey: MenuEntrance.animationKey) != nil)
    }
}

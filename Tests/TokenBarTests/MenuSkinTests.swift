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
            if env["TOKENBAR_TEST_SHORT_MENU"] == "1" {
                settings.setDashboardSection(.recentSessions, isVisible: false)
                settings.setDashboardSection(.activity, isVisible: false)
            }
            model.scope = env["TOKENBAR_DEMO_SCOPE"].flatMap(DashboardScope.init(rawValue:)) ?? .codex
            await Task.yield()
            let capture = MenuSkinCapture(controller: controller, destination: URL(fileURLWithPath: path))
            try await capture.capture(on: screen)
            #expect(capture.result == 0)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                #expect(capture.smallestScale < 0.85)
                #expect(capture.anchorError < 0.5)
                let start = try #require(capture.previewFrame)
                let finish = try #require(capture.finalFrame)
                #expect(abs(start.maxY - finish.maxY) <= 1)
                #expect(abs(start.minX - finish.minX) <= 1)
                #expect(capture.mainQueueActive)
            }
            #expect(controller.menuPopForTesting.previewWindow == nil)
            #expect(!controller.menuPopForTesting.isPresenting)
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

    @Test("The entire pop scales about one point, starting at the first committed frame")
    func menuEntrance() throws {
        let group = MenuPopPresenter.animation()
        #expect(group.beginTime == 0)
        #expect((0.15...0.25).contains(group.duration))
        let animations = try #require(group.animations as? [CABasicAnimation])
        let zoom = try #require(animations.first(where: { $0.keyPath == "transform.scale" }))
        #expect(zoom.duration == group.duration)
        #expect(try #require(zoom.fromValue as? Double) < 0.5)
        #expect(zoom.toValue as? Int == 1)
        let opacity = try #require(animations.first(where: { $0.keyPath == "opacity" }))
        #expect(opacity.duration <= group.duration)
    }

    @Test("Cancelling an opening releases the preview and never opens the menu later")
    func cancelPop() async throws {
        _ = NSApplication.shared
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let pop = MenuPopPresenter()
        let menu = NSMenu()
        let item = NSMenuItem(title: "test", action: nil, keyEquivalent: "")
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 40))
        item.view = row
        menu.addItem(item)
        let priorParent = row.superview
        let placement = try #require(MenuPopPlacement(
            source: CGRect(x: -5000, y: -2000, width: 80, height: 24), clickX: -4980,
            visibleFrame: CGRect(x: -5500, y: -2700, width: 1000, height: 700),
            menuSize: CGSize(width: 220, height: 50)))
        var results: [Bool] = []
        pop.present(menu: menu, placement: placement, source: .zero, skin: .classic) { results.append($0) }
        #expect(item.view === row)
        #expect(row.superview === priorParent)
        #expect(pop.previewLayer?.anchorPoint == CGPoint(x: placement.anchorX, y: 1))
        pop.cancel()
        pop.cancel()
        try await Task.sleep(for: .milliseconds(260))
        #expect(results == [false])
        #expect(!pop.isPresenting)
        #expect(pop.previewWindow == nil)
    }
}

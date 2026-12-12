import Testing
import TokenBarCore
@testable import TokenBar

struct SettingsNavigationTests {
    @Test("Search finds pages by control labels and English keywords")
    func searchesControlsAcrossSections() {
        #expect(SettingsPage.general.matches("后台刷新间隔"))
        #expect(SettingsPage.appearance.matches("跟随系统"))
        #expect(SettingsPage.platforms.matches("  claude  code "))
        #expect(SettingsPage.records.matches("utc 会话上限"))
        #expect(SettingsPage.sync.matches("服务器 url"))
        #expect(SettingsPage.memory.matches("记忆指标"))
        #expect(SettingsPage.quota.matches("测试动画"))
        #expect(SettingsPage.quota.matches("按工作日计算每周使用进度"))
        #expect(SettingsPage.general.matches("打开登录项设置"))
        #expect(SettingsPage.appearance.matches("显示背景纹理"))
        #expect(SettingsPage.searchesAppearanceOptions("使用紧凑布局"))
        #expect(SettingsPage.menuBar.matches("显示速率折线图"))
        #expect(SettingsPage.pricing.matches("管理模型单价…"))
        #expect(SettingsPage.records.matches("悬停时显示完整请求内容"))
        for section in TokenBarDashboardSection.allCases {
            #expect(SettingsPage.dashboard.matches(section.displayName))
        }
        #expect(!SettingsPage.sync.matches("服务器 表盘"))
    }

    @Test("Both names of every bundled skin route search to the appearance page")
    func searchesBundledSkinNames() {
        for skin in TokenBarSkinID.allCases {
            #expect(SettingsPage.appearance.matches(skin.displayName))
            #expect(SettingsPage.appearance.matches(skin.englishName))
        }
    }
}

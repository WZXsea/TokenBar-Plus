import AppKit
import Testing
import TokenBarCore
@testable import TokenBar

@MainActor
struct WorkBuddyIntegrationTests {
    private var quota: QuotaSnapshot {
        QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            accountCredits: WorkBuddyAccountCredits(remaining: 1_425.5, groups: []))
    }

    @Test("WorkBuddy preserves the balance section and omits weekly quota rows")
    func dashboardLayout() {
        let quota = self.quota
        let sections: [TokenBarDashboardSection] = [.speed, .quota, .today, .weeklyReset, .activity]
        #expect(DashboardSummaryView.summarySections(sections, providesQuota: true,
                    platform: .workbuddy) == [.speed, .quota, .today, .activity])
        #expect(DashboardSummaryView.summarySections([.today, .weeklyReset], providesQuota: true,
                    platform: .workbuddy) == [.today])
        let todayHeight = DashboardSectionContentView.preferredHeight(for: .today, quota: quota,
            platform: .workbuddy)
        #expect(todayHeight == DashboardSectionContentView.preferredHeight(for: .today, quota: nil,
                    providesQuota: false))
        let quotaHeight = DashboardSectionContentView.preferredHeight(for: .quota, quota: quota,
            platform: .workbuddy)
        #expect(quotaHeight == DashboardSectionContentView.preferredHeight(for: .quota, quota: quota,
                    showsWeeklyUsage: true, platform: .workbuddy))
        #expect(quotaHeight > DashboardSectionContentView.preferredHeight(for: .quota, quota: nil,
                    platform: .workbuddy))
    }

    @Test("The WorkBuddy balance and rate occupy one independently selectable menu-bar region")
    func statusLayout() throws {
        let quota = self.quota
        let balance = StatusBarMetricPresentation(metric: .weeklyRemaining, snapshot: nil,
            quota: quota, platform: .workbuddy)
        #expect(balance.detailText?.contains("积分") == true)
        #expect(balance.compactText?.contains("%") == false)
        let unavailable = StatusBarMetricPresentation(metric: .sessionRemaining, snapshot: nil,
            quota: nil, platform: .workbuddy)
        #expect(unavailable.compactText == "—")
        #expect(unavailable.detailText?.contains("积分") == true)
        let layout = StatusLabelRenderer.layout(contents: [
            StatusBarPlatformContent(scope: .codex, top: "24t/s", bottom: "61%", topIsSpeed: true),
            StatusBarPlatformContent(scope: .workbuddy, top: "45t/s", bottom: balance.compactText, topIsSpeed: true),
        ])
        #expect(PlatformStatusIcon.image(for: .workbuddy)?.isTemplate == true)
        #expect(layout.regions.map(\.scope) == [.codex, .workbuddy])
        let region = try #require(layout.regions.last)
        #expect(layout.scope(at: region.centerX) == .workbuddy)
    }

    @Test("Local WorkBuddy sessions open the installed application")
    func localApplicationLaunch() throws {
        let session = SessionSummary(id: "workbuddy-session", workspaceLabel: nil,
            startedAtMs: 1_000, endedAtMs: 2_000, tokens: .zero, costUsd: 0,
            models: [], requests: [], platform: .workbuddy)
        var launches = 0
        let launcher = SessionLauncher(launchWorkBuddyApplication: { launches += 1; return true })
        try launcher.open(session)
        #expect(launches == 1)
    }
}

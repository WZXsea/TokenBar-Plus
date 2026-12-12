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

    @Test("Credit details grow the fixed menu row only when expanded")
    func creditDetailsHeight() {
        let groups = [
            WorkBuddyCreditGroup(name: "平台奖励积分", remaining: 500,
                expiresAt: Date(), dateLabel: "最近到期"),
            WorkBuddyCreditGroup(name: "购买积分", remaining: 0, expiresAt: nil),
        ]
        let credits = WorkBuddyAccountCredits(remaining: 500, groups: groups)
        let quota = QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: Date(), accountCredits: credits)
        let compact = DashboardSectionContentView.preferredHeight(for: .quota, quota: quota, platform: .workbuddy)
        let expanded = DashboardSectionContentView.preferredHeight(for: .quota, quota: quota, platform: .workbuddy,
            workBuddyDetailsExpanded: true)
        #expect(compact == WorkBuddyCreditsSection.preferredHeight(for: credits, expanded: false) + 1)
        #expect(expanded == WorkBuddyCreditsSection.preferredHeight(for: credits, expanded: true) + 1)
        #expect(expanded - compact >= 40)
        #expect(WorkBuddyCreditsSection.preferredHeight(for: nil, expanded: true) ==
            WorkBuddyCreditsSection.preferredHeight(for: nil, expanded: false))
    }

    @Test("Daily charge labels use the statistics time zone and distinguish zero from missing coverage")
    func dailyChargeLabels() throws {
        let asOf = try Date.ISO8601FormatStyle().parse("2026-01-01T00:15:00Z")
        let localZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(WorkBuddyDailyChargesSection.dateText(asOf, timeZone: localZone) == "12/31")
        #expect(WorkBuddyDailyChargesSection.dateText(asOf, timeZone: .gmt) == "01/01")

        let missing = WorkBuddyDailyCharge(date: asOf.addingTimeInterval(-86_400), amount: nil, coverage: .unknown)
        let partial = WorkBuddyDailyCharge(date: asOf.addingTimeInterval(-43_200), amount: 12, coverage: .partial)
        let zero = WorkBuddyDailyCharge(date: asOf, amount: 0, coverage: .complete)
        #expect(WorkBuddyDailyChargesSection.amountText(missing) == "—")
        #expect(WorkBuddyDailyChargesSection.amountText(partial) == "12")
        #expect(WorkBuddyDailyChargesSection.amountText(zero) == "0")

        let mixed = WorkBuddyDailyChargesSection(days: [missing, partial, zero], asOf: asOf, timeZone: localZone)
        #expect(mixed.cutoffText == "今日累计至 2025-12-31 16:15")
        #expect(mixed.coverageText == "* 部分覆盖 · — 缺少记录")

        let stale = WorkBuddyDailyChargesSection(days: [missing], asOf: asOf, timeZone: .gmt)
        #expect(stale.cutoffText == "账单截至 2026-01-01 00:15")
        #expect(stale.coverageText == "— 缺少记录")

        let unavailable = WorkBuddyDailyChargesSection(days: [missing], asOf: nil, timeZone: .gmt)
        #expect(unavailable.cutoffText == "官网账单待获取")
        #expect(unavailable.coverageText == nil)
    }

    @Test("Loading the ledger preserves the menu row height")
    func ledgerKeepsMenuHeight() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ledger = WorkBuddyCreditLedger(asOf: now, coveredFrom: now.addingTimeInterval(-86_400), events: [])
        let credits = WorkBuddyAccountCredits(remaining: 500, groups: [], ledger: ledger)
        let loaded = QuotaSnapshot(session: nil, weekly: nil, resetCredits: nil, updatedAt: now, accountCredits: credits)
        #expect(DashboardSectionContentView.preferredHeight(for: .quota, quota: loaded, platform: .workbuddy) ==
            DashboardSectionContentView.preferredHeight(for: .quota, quota: self.quota, platform: .workbuddy))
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

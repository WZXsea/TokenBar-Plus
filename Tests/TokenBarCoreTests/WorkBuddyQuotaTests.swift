import Foundation
import Testing
@testable import TokenBarCore

struct WorkBuddyQuotaTests {
    private let observedAt = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    @Test("uses the official credits overview in the window, navigation policy, and page observer")
    func usesCreditsOverviewRoute() throws {
        let portal = WorkBuddyAccountConnection.portalURL

        #expect(portal.absoluteString == "https://www.workbuddy.cn/profile/credits-usage")
        #expect(WorkBuddyAccountConnection.isPortal(portal))
        #expect(WorkBuddyAccountConnection.isPortal(URL(string: portal.absoluteString + "/")))
        #expect(!WorkBuddyAccountConnection.isPortal(URL(string: "https://www.workbuddy.cn/profile/plans-usage")))
        #expect(!WorkBuddyAccountConnection.isPortal(URL(string: "https://example.com/profile/credits-usage")))
        #expect(WorkBuddyAccountConnection.creditScript.contains("const portalPath = \"\(portal.path)\";"))
    }

    @Test("reads account credits and Shanghai dates independently of the quota windows")
    func readsAccountSummary() throws {
        let summary = try decode("""
        {
          "remaining": 1250.125,
          "groups": [
            {"kind":"plan_base","remaining":250},
            {"kind":"benefit","remaining":600.125},
            {"kind":"benefit","remaining":400}
          ],
          "displayedRemaining": 1250.13,
          "displayedPlan": "体验版",
          "displayedGroups": [
            {"name":"套餐基础积分","date":"下次刷新时间 2026/12/31 23:59:59","remaining":250},
            {"name":"平台奖励积分","date":"最近到期时间 2026/12/11 00:00:00","remaining":1000.13}
          ]
        }
        """)
        let snapshot = try summary.snapshot(at: self.observedAt)
        let dates = ISO8601DateFormatter()

        #expect(snapshot.origin == .liveProvider)
        #expect(snapshot.updatedAt == self.observedAt)
        #expect(snapshot.planDisplayName == "体验版")
        #expect(snapshot.session == nil && snapshot.weekly == nil && snapshot.resetCredits == nil)
        #expect(snapshot.accountCredits == WorkBuddyAccountCredits(remaining: 1250.125, groups: [
            WorkBuddyCreditGroup(
                name: "套餐基础积分", remaining: 250, expiresAt: dates.date(from: "2026-12-31T15:59:59Z"),
                dateLabel: "下次刷新"),
            WorkBuddyCreditGroup(
                name: "平台奖励积分", remaining: 1000.125, expiresAt: dates.date(from: "2026-12-10T16:00:00Z"),
                dateLabel: "最近到期"),
        ]))
    }

    @Test("decodes a stored credit group without a date label")
    func decodesEarlierSnapshots() throws {
        let data = Data(#"{"name":"购买积分","remaining":11,"expiresAt":12}"#.utf8)

        let group = try JSONDecoder().decode(WorkBuddyCreditGroup.self, from: data)

        #expect(group.expiresAt == Date(timeIntervalSinceReferenceDate: 12))
        #expect(group.dateLabel == nil)
    }

    @Test("preserves a reported zero and rejects an unknown balance")
    func distinguishesZeroFromMissing() throws {
        let zero = try decode("""
        {"remaining":0,"groups":[],"displayedGroups":[]}
        """)
        let unknown = try decode("""
        {"groups":[],"displayedGroups":[]}
        """)

        #expect(try zero.snapshot(at: self.observedAt).accountCredits?.remaining == 0)
        #expect(throws: WorkBuddyQuotaServiceError.invalidResponse) {
            try unknown.snapshot(at: self.observedAt)
        }
    }

    @Test("uses the official page's displayed breakdown when the server omits credit groups")
    func fillsMissingGroups() throws {
        let summary = try decode("""
        {
          "groups": [],
          "displayedRemaining": 32.17,
          "displayedGroups": [{"name":"平台奖励积分","remaining":32.17,"date":"暂无到期时间"}]
        }
        """)

        let snapshot = try summary.snapshot(at: self.observedAt)
        #expect(snapshot.accountCredits == WorkBuddyAccountCredits(remaining: 32.17, groups: [
            WorkBuddyCreditGroup(name: "平台奖励积分", remaining: 32.17, expiresAt: nil),
        ]))
    }

    private func decode(_ json: String) throws -> WorkBuddyPortalSummary {
        try JSONDecoder().decode(WorkBuddyPortalSummary.self, from: Data(json.utf8))
    }
}

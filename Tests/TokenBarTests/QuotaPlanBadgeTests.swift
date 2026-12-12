import Foundation
import Testing
import TokenBarCore
@testable import TokenBar

@MainActor
@Suite("Quota plan badges")
struct QuotaPlanBadgeTests {
    @Test("Provider plan metadata gives Pro a premium text badge and Plus a standard badge")
    func recognizedPlans() {
        let pro = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "pro"))
        #expect(pro?.title == "PRO")
        #expect(pro?.style == .premium)
        #expect(pro?.helpText.contains("pro") == true)
        let plus = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "plus", hasSession: true))
        #expect(plus?.title == "PLUS")
        #expect(plus?.style == .standard)
    }

    @Test("Antigravity badges use a short label and keep the full subscription name")
    func antigravityPlans() {
        let pro = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "Google AI Pro"))
        #expect(pro?.title == "PRO")
        #expect(pro?.style == .premium)
        #expect(pro?.helpText == "套餐：Google AI Pro")
        let ultra = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "Google AI Ultra"))
        #expect(ultra?.title == "ULTRA")
        #expect(ultra?.style == .premium)
        let trial = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "Google AI Pro (Trial)"))
        #expect(trial?.title == "PRO TRIAL")
        #expect(trial?.style == .standard)
        let plus = QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: "Google AI Plus"))
        #expect(plus?.title == "PLUS")
        #expect(plus?.style == .standard)
        #expect(QuotaPlanBadgePresentation(snapshot: self.snapshot(plan: nil)) == nil)
    }

    @Test("Quota rows and height follow returned windows independently of the plan badge")
    func providerWindowsRemainAuthoritative() {
        let proWeekly = self.snapshot(plan: "pro")
        let plusWithSession = self.snapshot(plan: "plus", hasSession: true)
        let single = DashboardLayout.quotaHeight(quota: proWeekly)
        let dual = DashboardLayout.quotaHeight(quota: plusWithSession)
        #expect(dual > single)
        #expect(single > DashboardLayout.quotaHeight(quota: nil))
        #expect(DashboardLayout.quotaHeight(quota: self.snapshot(plan: "plus")) == single)
        #expect(DashboardLayout.quotaHeight(quota: self.snapshot(plan: "pro", hasSession: true)) == dual)
        #expect(DashboardLayout.quotaHeight(quota: self.snapshot(plan: nil)) == single)
    }

    @Test("A reset time without measured usage has no colored day or false percentage")
    func unknownUsage() {
        let window = QuotaWindowSnapshot(usedPercent: 0, windowMinutes: 10_080, resetsAt: Date(), usageKnown: false)
        #expect(QuotaDialHistory(weekly: window, days: nil).dates.isEmpty)
        let snapshot = self.snapshot(plan: nil)
        let breakdown = WeeklyQuotaDayBreakdown(snapshot: snapshot, history: nil, at: snapshot.updatedAt,
            statisticsTimeZone: .utc)
        let measured = QuotaDialHistory(weekly: snapshot.weekly, days: breakdown)
        #expect(measured.dates.count == 7)
        #expect(measured.dates.last?.isToday == true)
        #expect(measured.dates.allSatisfy { $0.value == nil })
        #expect(measured.segments.isEmpty)
        #expect(measured.undatedPercent == 40)
    }

    private func snapshot(plan: String?, hasSession: Bool = false) -> QuotaSnapshot {
        QuotaSnapshot(
            session: hasSession ? QuotaWindowSnapshot(usedPercent: 20, windowMinutes: 300, resetsAt: nil) : nil,
            weekly: QuotaWindowSnapshot(usedPercent: 40, windowMinutes: 10_080, resetsAt: nil),
            resetCredits: nil,
            updatedAt: Date(timeIntervalSince1970: 1_792_200_000),
            planType: plan)
    }
}

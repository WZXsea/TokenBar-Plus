import Foundation
import Testing
@testable import TokenBarCore

@Suite("Model-stacked history")
struct HistoryModelStackTests {
    @Test("Daily stacks merge providers while retaining the source totals in week and month views")
    func dailyStacks() {
        let days = [self.day("2026-11-09", tokens: 100, cost: 5, requests: 4, models: [
            self.model("model-a", provider: "one", tokens: 30, cost: 1),
            self.model("model-b", provider: "one", tokens: 50, cost: 3),
            self.model("model-a", provider: "two", tokens: 20, cost: 1),
        ])]
        for range in [ActivityHistoryRange.week, .month] {
            let data = self.presentation(days, range: range)
            let bucket = data.buckets.first { $0.id == "2026-11-09" }
            #expect(bucket?.tokens == 100)
            #expect(bucket?.costUsd == 5)
            #expect(bucket?.requestCount == 4)
            #expect(bucket?.models.map(\.model) == ["model-a", "model-b"])
            #expect(bucket?.models.map(\.tokens) == [50, 50])
            #expect(data.modelTotals.map(\.model) == ["model-a", "model-b"])
            #expect(data.modelTotals.map(\.costUsd) == [2, 3])
        }
    }

    @Test("Year view combines models across days and preserves month and range totals")
    func monthlyStacks() {
        let data = self.presentation([
            self.day("2026-10-01", tokens: 100, cost: 2, requests: 3,
                     models: [self.model("model-a", tokens: 100, cost: 2)]),
            self.day("2026-10-31", tokens: 200, cost: 4, requests: 5,
                     models: [self.model("model-b", tokens: 200, cost: 4)]),
            self.day("2026-11-09", tokens: 50, cost: 1, requests: 2,
                     models: [self.model("model-a", tokens: 50, cost: 1)]),
            self.day("2025-11-01", tokens: 999, cost: 99, requests: 99),
        ], range: .year)
        let october = data.buckets.first { $0.id == "2026-10" }
        #expect(data.buckets.count == 12)
        #expect(october?.tokens == 300)
        #expect(october?.costUsd == 6)
        #expect(october?.requestCount == 8)
        #expect(october?.models.map(\.tokens) == [100, 200])
        #expect(data.totalTokens == 350)
        #expect(data.modelTotals.map(\.model) == ["model-b", "model-a"])
        #expect(data.modelTotals.map(\.tokens) == [200, 150])
    }

    @Test("Missing, partial and inconsistent model details keep the daily total via unclassified usage")
    func unclassifiedUsage() {
        let data = self.presentation([
            self.day("2026-11-07", tokens: 100, cost: 5, requests: 4),
            self.day("2026-11-08", tokens: 100, cost: 5, requests: 4,
                     models: [self.model("model-a", tokens: 30, cost: 2)]),
            self.day("2026-11-09", tokens: 100, cost: 5, requests: 4,
                     models: [self.model("model-a", tokens: 150, cost: 6)]),
        ], range: .week)
        let partial = data.buckets.first { $0.id == "2026-11-08" }
        #expect(partial?.models.first { $0.model == "未分类" }?.tokens == 70)
        #expect(partial?.models.first { $0.model == "未分类" }?.costUsd == 3)
        #expect(data.buckets.allSatisfy { $0.models.reduce(0) { $0 + $1.tokens } == $0.tokens })
        #expect(data.modelTotals.map(\.model) == ["未分类", "model-a"])
        #expect(data.modelTotals.map(\.tokens) == [270, 30])
        #expect(data.buckets.reduce(0) { $0 + $1.costUsd } == 15)
        #expect(data.buckets.reduce(0) { $0 + $1.requestCount } == 12)
    }

    private func presentation(_ days: [DailySummary], range: ActivityHistoryRange) -> ActivityHistoryPresentation {
        ActivityHistoryPresentation(
            days: days, range: range,
            now: ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!,
            timeZone: TimeZone(secondsFromGMT: 0)!)
    }

    private func day(_ date: String, tokens: Int64, cost: Double, requests: Int,
                     models: [DailyModelSummary] = []) -> DailySummary {
        DailySummary(date: date, tokens: self.tokens(tokens), costUsd: cost,
                     requestCount: requests, sessionCount: 1, models: models)
    }

    private func model(_ model: String, provider: String = "fixture", tokens: Int64, cost: Double) -> DailyModelSummary {
        DailyModelSummary(model: model, provider: provider, tokens: self.tokens(tokens), costUsd: cost,
                          requestCount: 4, sessionCount: 1)
    }

    private func tokens(_ count: Int64) -> TokenBreakdown {
        TokenBreakdown(input: count, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
    }
}

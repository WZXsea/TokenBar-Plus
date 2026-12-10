import Foundation
import Testing
@testable import TokenBarCore

@Suite("History model visibility")
struct HistoryModelFilterTests {
    @Test("Hiding the dominant model recomputes visible stacks, totals and scale without mutating source data")
    func hidesDominantModel() {
        let original = self.presentation()
        let filtered = original.excludingModels(["model-a"])
        let ninth = filtered.buckets.first { $0.id == "2026-11-09" }
        let tenth = filtered.buckets.first { $0.id == "2026-11-10" }
        #expect(ninth?.models.map(\.model) == ["model-b", "model-c"])
        #expect(ninth?.tokens == 10)
        #expect(ninth?.costUsd == 1)
        #expect(ninth?.requestCount == 7)
        #expect(tenth?.tokens == 30)
        #expect(tenth?.costUsd == 3)
        #expect(tenth?.requestCount == 2)
        #expect(filtered.totalTokens == 40)
        #expect(filtered.maximumTokens == 30)
        #expect(filtered.modelTotals.map(\.model) == ["model-b", "model-c"])
        #expect(filtered.modelTotals.map(\.tokens) == [25, 15])
        #expect(original.totalTokens == 140)
        #expect(original.maximumTokens == 100)
        #expect(original.modelTotals.map(\.model) == ["model-a", "model-b", "model-c"])
        #expect(filtered.buckets.map(\.id) == original.buckets.map(\.id))
        #expect(filtered.buckets.map(\.date) == original.buckets.map(\.date))
    }

    @Test("Hiding every model retains the complete calendar and clearing visibility restores all source values")
    func allHiddenAndRestored() {
        let original = self.presentation()
        let filtered = original.excludingModels(Set(original.modelTotals.map(\.model)))
        #expect(filtered.buckets.count == 7)
        #expect(filtered.buckets.map(\.id) == original.buckets.map(\.id))
        #expect(filtered.buckets.allSatisfy { $0.tokens == 0 && $0.costUsd == 0 && $0.models.isEmpty })
        #expect(filtered.buckets.map(\.requestCount) == original.buckets.map(\.requestCount))
        #expect(filtered.totalTokens == 0)
        #expect(filtered.maximumTokens == 0)
        #expect(filtered.modelTotals.isEmpty)
        let restored = original.excludingModels([])
        #expect(restored.buckets == original.buckets)
        #expect(restored.modelTotals == original.modelTotals)
        #expect(restored.range == original.range)
        #expect(restored.timeZone == original.timeZone)
    }

    @Test("Unknown hidden names preserve source costs and counts even when model costs differ from source totals")
    func unknownNamesKeepSourceTotals() {
        let original = self.presentation()
        let unchanged = original.excludingModels(["absent-model"])
        #expect(unchanged.buckets == original.buckets)
        #expect(unchanged.modelTotals == original.modelTotals)
        #expect(unchanged.totalTokens == 140)
        #expect(unchanged.buckets.first { $0.id == "2026-11-09" }?.costUsd == 12)
        #expect(unchanged.buckets.reduce(0) { $0 + $1.requestCount } == 9)
    }

    @Test("Hiding a model used on another day preserves unaffected source costs")
    func unaffectedDaysKeepSourceCosts() {
        let original = ActivityHistoryPresentation(days: [
            self.day("2026-11-09", values: [("model-a", 100, 10)], sourceCost: 12, requests: 7),
            self.day("2026-11-10", values: [("model-d", 20, 2)], sourceCost: 2, requests: 2),
        ], range: .week, now: ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!,
        timeZone: TimeZone(secondsFromGMT: 0)!)
        let filtered = original.excludingModels(["model-d"])
        let ninth = filtered.buckets.first { $0.id == "2026-11-09" }
        #expect(ninth == original.buckets.first { $0.id == "2026-11-09" })
        #expect(ninth?.costUsd == 12)
        #expect(filtered.buckets.first { $0.id == "2026-11-10" }?.costUsd == 0)
        #expect(filtered.totalTokens == 100)
    }

    private func presentation() -> ActivityHistoryPresentation {
        ActivityHistoryPresentation(days: [
            self.day("2026-11-09", values: [("model-a", 90, 9), ("model-b", 5, 0.5), ("model-c", 5, 0.5)],
                     sourceCost: 12, requests: 7),
            self.day("2026-11-10", values: [("model-a", 10, 1), ("model-b", 20, 2), ("model-c", 10, 1)],
                     sourceCost: 4, requests: 2),
        ], range: .week, now: ISO8601DateFormatter().date(from: "2026-11-10T12:00:00Z")!,
        timeZone: TimeZone(secondsFromGMT: 0)!)
    }

    private func day(_ date: String, values: [(String, Int64, Double)], sourceCost: Double, requests: Int) -> DailySummary {
        let models = values.map { name, count, cost in
            DailyModelSummary(model: name, provider: "fixture", tokens: self.tokens(count), costUsd: cost,
                              requestCount: requests, sessionCount: 1)
        }
        return DailySummary(date: date, tokens: self.tokens(values.reduce(0) { $0 + $1.1 }),
                            costUsd: sourceCost, requestCount: requests, sessionCount: 1, models: models)
    }

    private func tokens(_ count: Int64) -> TokenBreakdown {
        TokenBreakdown(input: count, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)
    }
}

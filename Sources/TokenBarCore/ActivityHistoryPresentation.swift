import Foundation

public enum ActivityHistoryRange: String, CaseIterable, Identifiable, Sendable {
    case week, month, year
    public var id: Self { self }
    public var title: String { switch self { case .week: "周"; case .month: "月"; case .year: "年" } }
    public var subtitle: String { switch self { case .week: "近 7 天"; case .month: "近 30 天"; case .year: "近 12 个月" } }
}

public struct ActivityHistoryModelUsage: Identifiable, Equatable, Sendable {
    public var id: String { self.model }
    public let model: String
    public let tokens: Int64
    public let costUsd: Double

    public init(model: String, tokens: Int64, costUsd: Double) {
        self.model = model
        self.tokens = tokens
        self.costUsd = costUsd
    }
}

public struct ActivityHistoryBucket: Identifiable, Equatable, Sendable {
    public let id: String
    public let date: Date
    public let tokens: Int64
    public let costUsd: Double
    public let requestCount: Int
    public let models: [ActivityHistoryModelUsage]

    public init(id: String, date: Date, tokens: Int64, costUsd: Double, requestCount: Int,
                models: [ActivityHistoryModelUsage] = []) {
        self.id = id
        self.date = date
        self.tokens = tokens
        self.costUsd = costUsd
        self.requestCount = requestCount
        self.models = models
    }
}

/// Calendar boundaries use the statistics timezone, matching the helper's daily summaries.
public struct ActivityHistoryPresentation: Sendable {
    public let buckets: [ActivityHistoryBucket]
    public let range: ActivityHistoryRange
    public let timeZone: TimeZone
    public let modelTotals: [ActivityHistoryModelUsage]
    public var totalTokens: Int64 { self.buckets.reduce(0) { historySaturatingAdd($0, $1.tokens) } }
    public var maximumTokens: Int64 { self.buckets.map(\.tokens).max() ?? 0 }

    public init(days: [DailySummary], range: ActivityHistoryRange, now: Date, timeZone: TimeZone) {
        self.range = range
        self.timeZone = timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let today = calendar.startOfDay(for: now)
        let monthly = range == .year
        let end = monthly ? calendar.date(from: calendar.dateComponents([.year, .month], from: today))! : today
        let count = monthly ? 12 : range == .week ? 7 : 30
        let component: Calendar.Component = monthly ? .month : .day
        let starts = (0..<count).map { calendar.date(byAdding: component, value: $0 - count + 1, to: end)! }
        var values: [String: (Int64, Double, Int)] = [:]
        var modelsByBucket: [String: [String: ActivityHistoryModelUsage]] = [:]
        for day in days {
            guard let date = formatter.date(from: day.date), formatter.string(from: date) == day.date,
                  date <= today, date >= starts[0] else { continue }
            let key = monthly ? String(day.date.prefix(7)) : day.date
            let old = values[key] ?? (0, 0, 0)
            let (requests, overflow) = old.2.addingReportingOverflow(max(0, day.requestCount))
            values[key] = (historySaturatingAdd(old.0, max(0, day.tokens.total)),
                           old.1 + (day.costUsd.isFinite ? day.costUsd : 0), overflow ? Int.max : requests)
            for usage in Self.modelUsage(for: day) {
                let previous = modelsByBucket[key]?[usage.model]
                modelsByBucket[key, default: [:]][usage.model] = ActivityHistoryModelUsage(
                    model: usage.model,
                    tokens: historySaturatingAdd(previous?.tokens ?? 0, usage.tokens),
                    costUsd: (previous?.costUsd ?? 0) + usage.costUsd)
            }
        }
        self.buckets = starts.map { start in
            let dayKey = formatter.string(from: start)
            let key = monthly ? String(dayKey.prefix(7)) : dayKey
            let value = values[key] ?? (0, 0, 0)
            return ActivityHistoryBucket(
                id: key, date: start, tokens: value.0, costUsd: value.1, requestCount: value.2,
                models: (modelsByBucket[key] ?? [:]).values.sorted { $0.model < $1.model })
        }
        var totals: [String: ActivityHistoryModelUsage] = [:]
        for usage in self.buckets.flatMap(\.models) {
            let previous = totals[usage.model]
            totals[usage.model] = ActivityHistoryModelUsage(
                model: usage.model,
                tokens: historySaturatingAdd(previous?.tokens ?? 0, usage.tokens),
                costUsd: (previous?.costUsd ?? 0) + usage.costUsd)
        }
        self.modelTotals = totals.values.sorted {
            $0.tokens == $1.tokens ? $0.model < $1.model : $0.tokens > $1.tokens
        }
    }

    /// Filtering changes the displayed usage while preserving dates and source-wide turn counts.
    public func excludingModels(_ hiddenModels: Set<String>) -> Self {
        guard self.modelTotals.contains(where: { hiddenModels.contains($0.model) }) else { return self }
        let buckets = self.buckets.map { bucket in
            let visible = bucket.models.filter { !hiddenModels.contains($0.model) }
            guard visible.count != bucket.models.count else { return bucket }
            return ActivityHistoryBucket(
                id: bucket.id, date: bucket.date,
                tokens: visible.reduce(0) { historySaturatingAdd($0, $1.tokens) },
                costUsd: visible.reduce(0) { $0 + $1.costUsd },
                requestCount: bucket.requestCount, models: visible)
        }
        return Self(buckets: buckets, range: self.range, timeZone: self.timeZone,
                    modelTotals: self.modelTotals.filter { !hiddenModels.contains($0.model) })
    }

    private init(buckets: [ActivityHistoryBucket], range: ActivityHistoryRange,
                 timeZone: TimeZone, modelTotals: [ActivityHistoryModelUsage]) {
        self.buckets = buckets
        self.range = range
        self.timeZone = timeZone
        self.modelTotals = modelTotals
    }

    private static func modelUsage(for day: DailySummary) -> [ActivityHistoryModelUsage] {
        let total = max(0, day.tokens.total)
        guard total > 0 else { return [] }
        let cost = day.costUsd.isFinite ? day.costUsd : 0
        var models: [String: ActivityHistoryModelUsage] = [:]
        var knownTokens: Int64 = 0
        var knownCost = 0.0
        for entry in day.models {
            let tokens = max(0, entry.tokens.total)
            guard tokens > 0 else { continue }
            // 保留来源总量；不一致的明细留作未分类，避免生成虚构的模型份额。
            guard tokens <= total - knownTokens else {
                return [ActivityHistoryModelUsage(model: "未分类", tokens: total, costUsd: cost)]
            }
            knownTokens += tokens
            let name = entry.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = name.isEmpty ? "未分类" : name
            let entryCost = entry.costUsd.isFinite ? entry.costUsd : 0
            let previous = models[model]
            models[model] = ActivityHistoryModelUsage(
                model: model, tokens: historySaturatingAdd(previous?.tokens ?? 0, tokens),
                costUsd: (previous?.costUsd ?? 0) + entryCost)
            knownCost += entryCost
        }
        if knownTokens < total {
            let previous = models["未分类"]
            models["未分类"] = ActivityHistoryModelUsage(
                model: "未分类", tokens: historySaturatingAdd(previous?.tokens ?? 0, total - knownTokens),
                costUsd: (previous?.costUsd ?? 0) + max(0, cost - knownCost))
        }
        return models.values.sorted { $0.model < $1.model }
    }
}

private func historySaturatingAdd(_ lhs: Int64, _ rhs: Int64) -> Int64 {
    let (value, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? (rhs >= 0 ? Int64.max : Int64.min) : value
}

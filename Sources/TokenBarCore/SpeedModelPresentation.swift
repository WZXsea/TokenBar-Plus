import Foundation

/// Each model retains its own observations within the selected agent scope.
public struct SpeedModelPresentation: Equatable, Sendable {
    public let models: [String]
    public let points: [SpeedTrendPoint]
    public let summary: SpeedSummaryPresentation
    public let sampleTokensPerSecond: Double?

    public var latestModelSamples: [SpeedTrendPoint] {
        var seen: Set<String> = []
        return self.points.reversed().filter { seen.insert($0.model).inserted }
    }

    public init(snapshot: ActivitySnapshot?, platform: TokenPlatform, scope: SpeedAgentScope = .main,
                model: String? = nil, limit: Int = 30) {
        let observations = snapshot.map {
            RecordedSpeedSamples.newestFirst(snapshot: $0, platform: platform, scope: scope)
        } ?? []
        self.models = Array(Set(observations.map(\.model))).sorted()
        let limit = min(120, max(1, limit))
        var counts: [String: Int] = [:]
        let selected = observations.filter { observation in
            guard model == nil || observation.model == model,
                  counts[observation.model, default: 0] < limit else { return false }
            counts[observation.model, default: 0] += 1
            return true
        }
        self.points = selected.reversed().map(\.point)
        let tokens = selected.reduce(0.0) { $0 + $1.tokens }
        let duration = selected.reduce(0.0) { $0 + $1.durationMs }
        self.sampleTokensPerSecond = tokens > 0 && duration > 0 ? tokens * 1_000 / duration : nil
        if model == nil {
            self.summary = SpeedSummaryPresentation(snapshot: snapshot, platform: platform, scope: scope)
        } else {
            self.summary = SpeedSummaryPresentation(
                latestSample: selected.first?.summarySample, todayTokensPerSecond: nil)
        }
    }
}

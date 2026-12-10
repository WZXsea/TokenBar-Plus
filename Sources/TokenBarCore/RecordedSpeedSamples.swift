import Foundation

public enum SpeedAgentScope: String, CaseIterable, Sendable {
    case main
    case subagents
    case all

    public var displayName: String {
        switch self {
        case .main: "主"
        case .subagents: "子"
        case .all: "全部"
        }
    }

    func includes(_ request: RequestSummary) -> Bool {
        switch self {
        case .main: !request.isSubagent
        case .subagents: request.isSubagent
        case .all: true
        }
    }
}

/// Physical contributions can already combine calls within a logical turn.
/// Preserve each contribution's role and model instead of mixing parallel agents.
struct RecordedSpeedSample {
    let id: String
    let request: RequestSummary
    let tokens: Double
    let durationMs: Double

    var rate: Double { self.tokens * 1_000 / self.durationMs }
    var model: String {
        let name = self.request.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "未知模型" : name
    }

    var point: SpeedTrendPoint {
        SpeedTrendPoint(id: self.id, endedAtMs: self.request.endedAtMs,
                        tokensPerSecond: self.rate, model: self.model, isSubagent: self.request.isSubagent)
    }

    var summarySample: SpeedSummaryPresentation.Sample {
        SpeedSummaryPresentation.Sample(
            turnID: self.request.id, endedAtMs: self.request.endedAtMs,
            tokensPerSecond: self.rate,
            timeToFirstTokenMs: self.request.timeToFirstTokenMs.flatMap { $0 >= 0 ? $0 : nil })
    }
}

enum RecordedSpeedSamples {
    static func newestFirst(
        snapshot: ActivitySnapshot, platform: TokenPlatform, scope: SpeedAgentScope = .main
    ) -> [RecordedSpeedSample] {
        var samples: [RecordedSpeedSample] = []
        for session in snapshot.sessions where session.platformID == platform {
            for turn in session.requests {
                guard (turn.platform ?? session.platformID) == platform,
                      turn.startedAtMs >= 0, turn.endedAtMs > turn.startedAtMs,
                      turn.endedAtMs <= snapshot.generatedAtMs else { continue }
                for request in turn.physicalRequests {
                    guard scope.includes(request),
                          (request.platform ?? turn.platform ?? session.platformID) == platform,
                          request.startedAtMs >= 0, request.endedAtMs > request.startedAtMs,
                          request.endedAtMs <= snapshot.generatedAtMs,
                          let duration = request.modelDurationMs, duration > 0 else { continue }
                    let tokens = Double(max(0, request.tokens.output)) + Double(max(0, request.tokens.reasoning))
                    guard tokens > 0 else { continue }
                    let id = [platform.rawValue, session.id, turn.id, request.physicalSessionId, request.id]
                        .map { "\($0.utf8.count):\($0)" }.joined()
                    samples.append(RecordedSpeedSample(
                        id: id, request: request, tokens: tokens, durationMs: Double(duration)))
                }
            }
        }
        samples.sort {
            if $0.request.endedAtMs != $1.request.endedAtMs { return $0.request.endedAtMs > $1.request.endedAtMs }
            if $0.request.startedAtMs != $1.request.startedAtMs { return $0.request.startedAtMs > $1.request.startedAtMs }
            if $0.id != $1.id { return $0.id < $1.id }
            return $0.rate > $1.rate
        }
        var seen: Set<String> = []
        return samples.filter { seen.insert($0.id).inserted }
    }
}

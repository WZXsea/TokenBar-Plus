import Foundation
import Testing
@testable import TokenBarCore

struct SpeedParityTests {
    @Test func sharedSpeedFixtureMatchesNativePresentations() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ParityFixtures/speed.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.nowMs == fixture.snapshot.generatedAtMs)
        let scopes: [(SpeedAgentScope, Series)] = [
            (.main, fixture.expected.main),
            (.subagents, fixture.expected.subagents),
            (.all, fixture.expected.all),
        ]
        for (scope, expected) in scopes {
            let samples = RecordedSpeedSamples.newestFirst(
                snapshot: fixture.snapshot, platform: fixture.platform, scope: scope)
            let points = samples.prefix(120).reversed().map(Point.init)
            let trend = SpeedTrendPresentation(
                snapshot: fixture.snapshot, platform: fixture.platform, scope: scope, limit: 120)
            let model = SpeedModelPresentation(
                snapshot: fixture.snapshot, platform: fixture.platform, scope: scope, limit: 120)
            let latest = model.summary.latestSample

            #expect(points == expected.points)
            #expect(trend.points.map(\.tokensPerSecond) == expected.points.map(\.tokensPerSecond))
            #expect(trend.points.map(\.model) == expected.points.map(\.model))
            #expect(latest?.endedAtMs == expected.latest?.endedAtMs)
            #expect(latest?.tokensPerSecond == expected.latest?.tokensPerSecond)
            #expect(latest?.timeToFirstTokenMs == expected.latest?.timeToFirstTokenMs)
            #expect(model.sampleTokensPerSecond == expected.averageTokensPerSecond)
            #expect(model.summary.todayTokensPerSecond == fixture.expected.todayTokensPerSecond)
        }
    }

    private struct Fixture: Decodable {
        let platform: TokenPlatform
        let nowMs: Int64
        let snapshot: ActivitySnapshot
        let expected: Report
    }

    private struct Report: Decodable {
        let main: Series
        let subagents: Series
        let all: Series
        let todayTokensPerSecond: Double?
    }

    private struct Series: Decodable {
        let latest: Point?
        let averageTokensPerSecond: Double?
        let points: [Point]
    }

    private struct Point: Decodable, Equatable {
        let endedAtMs: Int64
        let model: String
        let tokensPerSecond: Double
        let isSubagent: Bool
        let timeToFirstTokenMs: Int64?
        let outputTokens: Int64
        let durationMs: Int64

        init(_ sample: RecordedSpeedSample) {
            self.endedAtMs = sample.request.endedAtMs
            self.model = sample.model
            self.tokensPerSecond = sample.rate
            self.isSubagent = sample.request.isSubagent
            self.timeToFirstTokenMs = sample.summarySample.timeToFirstTokenMs
            self.outputTokens = Int64(sample.tokens)
            self.durationMs = Int64(sample.durationMs)
        }
    }
}

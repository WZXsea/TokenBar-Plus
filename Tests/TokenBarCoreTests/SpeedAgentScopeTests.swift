import Foundation
import Testing
@testable import TokenBarCore

@Suite("Agent-scoped speed observations")
struct SpeedAgentScopeTests {
    @Test("Main and child samples of the same model retain their individual rates")
    func separatesSameModelAgents() {
        let snapshot = self.snapshot(contributions: [
            self.request("main", rate: 20, end: 1_000),
            self.request("child", rate: 100, end: 2_000, isSubagent: true),
        ])
        let main = SpeedModelPresentation(snapshot: snapshot, platform: .codex)
        let children = SpeedModelPresentation(snapshot: snapshot, platform: .codex, scope: .subagents)
        let all = SpeedModelPresentation(snapshot: snapshot, platform: .codex, scope: .all)
        #expect(main.summary.latestSample?.tokensPerSecond == 20)
        #expect(main.latestModelSamples.map(\.tokensPerSecond) == [20])
        #expect(children.summary.latestSample?.tokensPerSecond == 100)
        #expect(children.latestModelSamples.map(\.tokensPerSecond) == [100])
        #expect(all.points.map(\.tokensPerSecond) == [20, 100])
        #expect(all.summary.latestSample?.tokensPerSecond == 100)
        #expect(SpeedTrendPresentation(snapshot: snapshot, platform: .codex).points.map(\.tokensPerSecond) == [20])
    }

    @Test("The latest main sample replaces an older fast sample within one turn")
    func latestMainSample() {
        let snapshot = self.snapshot(contributions: [
            self.request("old", rate: 100, end: 1_000),
            self.request("latest", rate: 20, end: 2_000),
        ])
        let presentation = SpeedModelPresentation(snapshot: snapshot, platform: .codex)
        #expect(presentation.points.map(\.tokensPerSecond) == [100, 20])
        #expect(presentation.summary.latestSample?.tokensPerSecond == 20)
        #expect(presentation.latestModelSamples.map(\.tokensPerSecond) == [20])
        #expect(SpeedSummaryPresentation(snapshot: snapshot, platform: .codex).latestSample?.tokensPerSecond == 20)
    }

    @Test("Child-only data stays available in the child scope while main awaits a sample")
    func childOnly() {
        let snapshot = self.snapshot(contributions: [self.request("child", rate: 100, end: 2_000, isSubagent: true)])
        #expect(SpeedModelPresentation(snapshot: snapshot, platform: .codex).points.isEmpty)
        #expect(SpeedSummaryPresentation(snapshot: snapshot, platform: .codex).latestSample == nil)
        #expect(SpeedTrendPresentation(snapshot: snapshot, platform: .codex).points.isEmpty)
        #expect(SpeedSummaryPresentation(snapshot: snapshot, platform: .codex, scope: .subagents)
            .latestSample?.tokensPerSecond == 100)
        #expect(SpeedModelPresentation(snapshot: snapshot, platform: .codex, scope: .all).points.count == 1)
    }

    @Test("Physical sample validation isolates platform, future timestamps and missing duration")
    func validatesPhysicalSamples() {
        let snapshot = self.snapshot(contributions: [
            self.request("valid", rate: 20, end: 1_000),
            self.request("other-platform", rate: 100, end: 2_000, platform: .claude),
            self.request("future", rate: 200, end: 11_000),
            self.request("untimed", rate: 300, end: 3_000, modelDurationMs: nil),
        ])
        let presentation = SpeedModelPresentation(snapshot: snapshot, platform: .codex)
        #expect(presentation.points.map(\.tokensPerSecond) == [20])
        #expect(presentation.summary.latestSample?.endedAtMs == self.time + 1_000)
        #expect(SpeedTrendPresentation(snapshot: snapshot, platform: .codex).points.map(\.tokensPerSecond) == [20])
    }

    @Test("Fresh child activity preserves the last main rate with its original idle deadline")
    func childActivityKeepsMainIdle() {
        let snapshot = self.snapshot(contributions: [
            self.request("main", rate: 20, end: 1_000),
            self.request("child", rate: 100, end: 100_000, isSubagent: true),
        ], generatedAtOffset: 100_000)
        let now = Date(timeIntervalSince1970: Double(self.time + 100_000) / 1_000)
        let activity = StatusBarSpeedActivity(snapshot: snapshot, platform: .codex, now: now)
        #expect(activity.tokensPerSecond == 20)
        #expect(!activity.isActive)
        #expect(activity.activeUntil == nil)
    }

    @Test("Legacy leaf requests retain their measured rate without contribution metadata")
    func legacyLeaf() {
        let snapshot = self.snapshot(requests: [self.request("legacy", rate: 20, end: 1_000)])
        #expect(SpeedSummaryPresentation(snapshot: snapshot, platform: .codex).latestSample?.tokensPerSecond == 20)
        #expect(SpeedModelPresentation(snapshot: snapshot, platform: .codex).latestModelSamples.map(\.tokensPerSecond) == [20])
    }

    private let time: Int64 = 1_800_000_000_000

    private func request(
        _ id: String, rate: Int64, end: Int64, isSubagent: Bool = false,
        platform: TokenPlatform = .codex, modelDurationMs: Int64? = 1_000,
        contributions: [RequestSummary]? = nil) -> RequestSummary
    {
        RequestSummary(
            id: id, sessionId: "session", physicalSessionId: isSubagent ? "child" : "main",
            isSubagent: isSubagent, agent: nil, model: "fixture", provider: "fixture",
            startedAtMs: self.time + end - 1_000, endedAtMs: self.time + end,
            durationMs: 1_000, modelDurationMs: modelDurationMs, timeToFirstTokenMs: 100,
            tokens: TokenBreakdown(input: 0, output: rate, cacheRead: 0, cacheWrite: 0, reasoning: 0),
            costUsd: 0, costSource: .unknown, promptPreview: nil, outputPreview: nil,
            sessionPath: nil, contributions: contributions, platform: platform)
    }

    private func snapshot(contributions: [RequestSummary], generatedAtOffset: Int64 = 10_000) -> ActivitySnapshot {
        self.snapshot(requests: [self.request("turn", rate: 999, end: generatedAtOffset, contributions: contributions)],
            generatedAtOffset: generatedAtOffset)
    }

    private func snapshot(requests: [RequestSummary], generatedAtOffset: Int64 = 10_000) -> ActivitySnapshot {
        ActivitySnapshot(
            schemaVersion: 11, generatedAtMs: self.time + generatedAtOffset, timezone: "UTC",
            today: .zero,
            sessions: [SessionSummary(
                id: "session", workspaceLabel: nil, startedAtMs: self.time,
                endedAtMs: self.time + generatedAtOffset, tokens: .zero, costUsd: 0,
                models: ["fixture"], requests: requests, platform: .codex)], days: [])
    }
}

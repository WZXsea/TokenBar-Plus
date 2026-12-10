import Foundation
import Testing
import TokenBarCore
@testable import TokenBar

@MainActor
struct SoftwareUpdateControllerTests {
    @Test("Automatic checks persist their interval and only prompt once per tag")
    func automaticCheckAndManualReopen() async throws {
        let (defaults, suite) = try self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = ControlledUpdateFeed()
        let release = self.makeRelease()
        let launchDate = Date(timeIntervalSince1970: 1_800_000_000)
        var now = launchDate
        var presentedTags: [String] = []
        func makeController() -> SoftwareUpdateController {
            SoftwareUpdateController(installedTag: "v1", defaults: defaults, feed: feed, now: { now }) {
                presentedTags.append($0.tag)
            }
        }

        let first = makeController()
        #expect(first.automaticallyChecks)
        first.start()
        try await self.complete(feed, request: 0, result: .success(release))
        try await self.waitUntil { !first.isChecking }
        #expect(presentedTags == [release.tag])
        #expect(first.statusText == nil)
        first.stop()

        now = launchDate.addingTimeInterval(12 * 60 * 60 - 1)
        let early = makeController()
        early.start()
        #expect(!early.isChecking)
        early.stop()

        now = launchDate.addingTimeInterval(12 * 60 * 60)
        let due = makeController()
        defer { due.stop() }
        due.start()
        try await self.complete(feed, request: 1, result: .success(release))
        try await self.waitUntil { !due.isChecking }
        #expect(presentedTags == [release.tag])

        due.checkNow()
        try await self.complete(feed, request: 2, result: .success(release))
        try await self.waitUntil { !due.isChecking }
        #expect(presentedTags == [release.tag, release.tag])
        #expect(due.statusText == "发现新版本 \(release.tag)。")
        #expect(await feed.checkedTags == ["v1", "v1", "v1"])
    }

    @Test("Automatic errors stay silent and retry after a persisted delay")
    func automaticRetryAndManualError() async throws {
        let (defaults, suite) = try self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = ControlledUpdateFeed()
        let launchDate = Date(timeIntervalSince1970: 1_800_000_000)
        var now = launchDate
        func makeController() -> SoftwareUpdateController {
            SoftwareUpdateController(installedTag: "v1", defaults: defaults, feed: feed, now: { now }) { _ in
                Issue.record("The feed provided no release to present.")
            }
        }

        let first = makeController()
        first.start()
        try await self.complete(feed, request: 0, result: .failure(URLError(.notConnectedToInternet)))
        try await self.waitUntil { !first.isChecking }
        #expect(first.statusText == nil)
        first.stop()

        now = launchDate.addingTimeInterval(30 * 60 - 1)
        let early = makeController()
        early.start()
        #expect(!early.isChecking)
        early.stop()

        now = launchDate.addingTimeInterval(30 * 60)
        let retry = makeController()
        defer { retry.stop() }
        retry.start()
        try await self.complete(feed, request: 1, result: .failure(URLError(.notConnectedToInternet)))
        try await self.waitUntil { !retry.isChecking }
        #expect(retry.statusText == nil)

        retry.checkNow()
        try await self.complete(feed, request: 2, result: .failure(URLError(.notConnectedToInternet)))
        try await self.waitUntil { !retry.isChecking }
        #expect(retry.statusText?.hasPrefix("检查更新失败") == true)
    }

    @Test("Disabling automatic checks discards stale responses and manual checks share a request")
    func disableAndMergeChecks() async throws {
        let (defaults, suite) = try self.makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let feed = ControlledUpdateFeed()
        let controller = SoftwareUpdateController(installedTag: "v1", defaults: defaults, feed: feed) { _ in
            Issue.record("A cancelled request must not present its release.")
        }
        defer { controller.stop() }
        controller.start()
        try await self.waitUntil { await feed.checkedTags.count == 1 }
        controller.automaticallyChecks = false
        #expect(!controller.isChecking)

        let relaunched = SoftwareUpdateController(installedTag: "v1", defaults: defaults, feed: feed) { _ in }
        #expect(!relaunched.automaticallyChecks)
        relaunched.start()
        #expect(!relaunched.isChecking)
        relaunched.stop()

        controller.checkNow()
        controller.checkNow()
        await feed.complete(request: 0, result: .success(self.makeRelease()))
        try await self.complete(feed, request: 1, result: .success(nil))
        try await self.waitUntil { !controller.isChecking }
        #expect(controller.statusText == "当前已是最新版本。")
        #expect(await feed.checkedTags.count == 2)
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "SoftwareUpdateControllerTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    private func makeRelease() -> TokenBarRelease {
        TokenBarRelease(tag: "v2", notes: "", pageURL: URL(string: "https://example.com/releases/v2")!,
            downloadURL: nil)
    }

    private func complete(
        _ feed: ControlledUpdateFeed, request: Int, result: Result<TokenBarRelease?, Error>
    ) async throws {
        try await self.waitUntil { await feed.checkedTags.count > request }
        await feed.complete(request: request, result: result)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !(await condition()) {
            try #require(clock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private actor ControlledUpdateFeed: TokenBarReleaseChecking {
    private(set) var checkedTags: [String] = []
    private var requests: [Int: CheckedContinuation<TokenBarRelease?, Error>] = [:]

    func newerRelease(than installedTag: String) async throws -> TokenBarRelease? {
        try await withCheckedThrowingContinuation { continuation in
            self.requests[self.checkedTags.count] = continuation
            self.checkedTags.append(installedTag)
        }
    }

    func complete(request: Int, result: Result<TokenBarRelease?, Error>) {
        self.requests.removeValue(forKey: request)?.resume(with: result)
    }
}

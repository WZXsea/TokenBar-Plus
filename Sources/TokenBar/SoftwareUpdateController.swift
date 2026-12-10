import Foundation
import Observation
import TokenBarCore

@MainActor
@Observable
final class SoftwareUpdateController {
    private enum Preference {
        static let automaticallyChecks = "softwareUpdate.automaticallyChecks"
        static let nextCheckDate = "softwareUpdate.nextCheckDate"
        static let presentedTags = "softwareUpdate.presentedTags"
    }

    private static let checkInterval: TimeInterval = 12 * 60 * 60
    private static let retryInterval: TimeInterval = 30 * 60

    let installedTag: String
    private(set) var isChecking = false
    private(set) var statusText: String?
    var automaticallyChecks: Bool {
        didSet {
            guard self.automaticallyChecks != oldValue else { return }
            self.defaults.set(self.automaticallyChecks, forKey: Preference.automaticallyChecks)
            if self.automaticallyChecks {
                self.scheduleAutomaticCheck()
            } else {
                self.cancelScheduledCheck()
                if !self.wantsManualFeedback { self.cancelCurrentCheck() }
            }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let feed: any TokenBarReleaseChecking
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let present: (TokenBarRelease) -> Void
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var wantsManualFeedback = false
    @ObservationIgnored private var scheduledCheck: Task<Void, Never>?
    @ObservationIgnored private var currentCheck: Task<Void, Never>?

    init(
        installedTag: String,
        defaults: UserDefaults = .standard,
        feed: any TokenBarReleaseChecking = TokenBarReleaseFeed(),
        now: @escaping () -> Date = Date.init,
        present: @escaping (TokenBarRelease) -> Void)
    {
        self.installedTag = installedTag
        self.defaults = defaults
        self.feed = feed
        self.now = now
        self.present = present
        self.automaticallyChecks = defaults.object(forKey: Preference.automaticallyChecks) as? Bool ?? true
    }

    func start() {
        self.isRunning = true
        self.scheduleAutomaticCheck()
    }

    func stop() {
        self.isRunning = false
        self.cancelScheduledCheck()
        self.cancelCurrentCheck()
    }

    func checkNow() {
        self.wantsManualFeedback = true
        self.statusText = nil
        self.beginCheck()
    }

    private func scheduleAutomaticCheck() {
        guard self.isRunning, self.automaticallyChecks,
              self.currentCheck == nil, self.scheduledCheck == nil else { return }
        let nextDate = self.defaults.object(forKey: Preference.nextCheckDate) as? Date
        let delay = min(nextDate?.timeIntervalSince(self.now()) ?? 0, Self.checkInterval)
        guard delay > 0 else {
            self.beginCheck()
            return
        }
        self.scheduledCheck = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            self.scheduledCheck = nil
            self.beginCheck()
        }
    }

    private func beginCheck() {
        guard self.currentCheck == nil else { return }
        self.cancelScheduledCheck()
        // Persist a short delay before requesting the feed so relaunching mid-request does not retry immediately.
        self.setNextCheck(after: Self.retryInterval)
        self.isChecking = true
        self.currentCheck = Task { [weak self, feed, installedTag] in
            guard !Task.isCancelled else { return }
            let result: Result<TokenBarRelease?, Error>
            do {
                result = .success(try await feed.newerRelease(than: installedTag))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            self?.finishCheck(result)
        }
    }

    private func finishCheck(_ result: Result<TokenBarRelease?, Error>) {
        let isManual = self.wantsManualFeedback
        self.currentCheck = nil
        self.isChecking = false
        self.wantsManualFeedback = false

        switch result {
        case .success(let release):
            self.setNextCheck(after: Self.checkInterval)
            self.scheduleAutomaticCheck()
            if isManual {
                self.statusText = release.map { "发现新版本 \($0.tag)。" } ?? "当前已是最新版本。"
            }
            if let release {
                self.presentRelease(release, isManual: isManual)
            }
        case .failure(let error):
            self.setNextCheck(after: Self.retryInterval)
            self.scheduleAutomaticCheck()
            if isManual {
                self.statusText = "检查更新失败：\(error.localizedDescription)"
            }
        }
    }

    private func setNextCheck(after interval: TimeInterval) {
        self.defaults.set(self.now().addingTimeInterval(interval), forKey: Preference.nextCheckDate)
    }

    private func presentRelease(_ release: TokenBarRelease, isManual: Bool) {
        var presentedTags = self.defaults.stringArray(forKey: Preference.presentedTags) ?? []
        if !presentedTags.contains(release.tag) {
            presentedTags.append(release.tag)
            self.defaults.set(presentedTags, forKey: Preference.presentedTags)
        } else if !isManual {
            return
        }
        self.present(release)
    }

    private func cancelScheduledCheck() {
        self.scheduledCheck?.cancel()
        self.scheduledCheck = nil
    }

    private func cancelCurrentCheck() {
        self.currentCheck?.cancel()
        self.currentCheck = nil
        self.isChecking = false
        self.wantsManualFeedback = false
    }
}

import AppKit
import Foundation
import WebKit

public extension Notification.Name {
    static let workBuddyAccountAuthorizationChanged = Notification.Name("WorkBuddyAccountAuthorizationChanged")
}

/// Isolates WorkBuddy's own login session in a dedicated WebKit profile.
@MainActor
public final class WorkBuddyAccountConnection: NSObject {
    public static let shared = WorkBuddyAccountConnection()

    public var isAuthorizing: Bool { self.loginWindow != nil }

    static let portalURL = URL(string: "https://www.workbuddy.cn/profile/credits-usage")!
    private static let enablementKey = "WorkBuddyPortalConnectionEnabled"
    private static let scopeKey = "WorkBuddyPortalAccountScope"
    private static let dataStoreID = UUID(uuidString: "D6F4AD25-5B20-44E6-83B8-265EBAD6620D")!
    private static let portalHost = "www.workbuddy.cn"
    private static let loginHosts: Set<String> = [
        portalHost, "workbuddy.cn", "open.weixin.qq.com", "login.weixin.qq.com",
        "login.work.weixin.qq.com", "work.weixin.qq.com", "graph.qq.com",
        "xui.ptlogin2.qq.com", "ssl.ptlogin2.qq.com", "cloud.tencent.com",
    ]

    private lazy var dataStore = WKWebsiteDataStore(forIdentifier: Self.dataStoreID)
    private var loginWindow: NSWindow?
    private var popupWindows: [ObjectIdentifier: NSWindow] = [:]
    private var generation = UUID()
    private var latestBalanceAt = Date.distantPast

    /// The dedicated website profile can switch users only in the connection window.
    var currentAccountScope: UUID? {
        let defaults = UserDefaults.standard
        guard !self.isAuthorizing, defaults.bool(forKey: Self.enablementKey) else { return nil }
        if let value = defaults.string(forKey: Self.scopeKey), let scope = UUID(uuidString: value) { return scope }
        let scope = UUID()
        defaults.set(scope.uuidString, forKey: Self.scopeKey)
        return scope
    }

    public func showLogin() {
        if let loginWindow = self.loginWindow {
            loginWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        self.generation = UUID()
        self.latestBalanceAt = .distantPast
        UserDefaults.standard.set(self.generation.uuidString, forKey: Self.scopeKey)
        UserDefaults.standard.set(true, forKey: Self.enablementKey)
        let webView = WKWebView(frame: .zero, configuration: self.configuration())
        webView.navigationDelegate = self
        webView.uiDelegate = self
        let window = self.makeWindow(for: webView, size: NSSize(width: 1050, height: 760))
        window.title = "WorkBuddy 官网账户 · 登录后关闭此窗口以刷新积分"
        self.loginWindow = window
        NotificationCenter.default.post(name: .workBuddyAccountAuthorizationChanged, object: self)
        webView.load(Self.portalRequest())
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func fetchQuota() async throws -> QuotaSnapshot {
        guard !self.isAuthorizing else { throw WorkBuddyQuotaServiceError.authorizationInProgress }
        guard let scope = self.currentAccountScope else {
            throw WorkBuddyQuotaServiceError.authorizationRequired
        }

        let generation = self.generation
        let webView = WKWebView(frame: .zero, configuration: self.configuration(observationScript: Self.creditScript))
        let navigation = WorkBuddyPortalNavigation()
        webView.navigationDelegate = navigation
        defer { webView.stopLoading() }
        webView.load(Self.portalRequest())

        let deadline = ContinuousClock.now + .seconds(12)
        var observed: (summary: WorkBuddyPortalSummary, at: Date)?
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard generation == self.generation else { throw CancellationError() }
            if let error = navigation.error {
                throw self.handlePortalError(error)
            }
            if Self.isPortal(webView.url), !webView.isLoading {
                let result = try? await webView.evaluateJavaScript("window.__tokenBarReadWorkBuddyCredits?.() ?? null")
                try Task.checkCancellation()
                guard generation == self.generation else { throw CancellationError() }
                if let json = result as? String, let data = json.data(using: .utf8) {
                    let observation = try JSONDecoder().decode(WorkBuddyPortalObservation.self, from: data)
                    if let summary = observation.summary {
                        let obtainedAt = observed?.at ?? Date()
                        observed = (summary, obtainedAt)
                        // The official view fills group dates after the resource summary request returns.
                        if summary.displayedRemaining != nil {
                            return try self.confirmedBalance(summary, at: obtainedAt, scope: scope)
                        }
                    } else if observation.needsLogin {
                        throw self.handlePortalError(.authorizationRequired)
                    } else if observation.invalidResponse {
                        throw WorkBuddyQuotaServiceError.invalidResponse
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        guard generation == self.generation else { throw CancellationError() }
        if let observed {
            return try self.confirmedBalance(observed.summary, at: observed.at, scope: scope)
        }
        throw WorkBuddyQuotaServiceError.requestUnavailable
    }

    private func confirmedBalance(_ summary: WorkBuddyPortalSummary, at date: Date, scope: UUID) throws -> QuotaSnapshot {
        let snapshot = try summary.snapshot(at: date, accountScope: scope)
        self.latestBalanceAt = max(self.latestBalanceAt, date)
        return snapshot
    }

    private func ledgerLoginError(asOf date: Date) -> any Error {
        if date < self.latestBalanceAt { return CancellationError() }
        return self.handlePortalError(.authorizationRequired)
    }

    func fetchCreditLedger(asOf: Date, expectedAccountScope: UUID) async throws -> WorkBuddyCreditLedger {
        guard !self.isAuthorizing else { throw WorkBuddyQuotaServiceError.authorizationInProgress }
        guard let scope = self.currentAccountScope else {
            throw WorkBuddyQuotaServiceError.authorizationRequired
        }
        guard scope == expectedAccountScope else { throw CancellationError() }

        let generation = self.generation
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1150, height: 820), configuration: self.configuration(
            observationScript: WorkBuddyPortalLedgerReader.script))
        let navigation = WorkBuddyPortalNavigation(allowsLedgerDetails: true)
        webView.navigationDelegate = navigation
        defer { webView.stopLoading() }
        webView.load(Self.portalRequest())

        let started = ContinuousClock.now
        let deadline = started + .seconds(25)
        var best: WorkBuddyCreditLedger?
        var openedDetails = false
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard generation == self.generation else { throw CancellationError() }
            if let error = navigation.error {
                if case .authorizationRequired = error { throw self.ledgerLoginError(asOf: asOf) }
                if let best { return best }
                throw error
            }
            if !webView.isLoading && (Self.isPortal(webView.url) || WorkBuddyPortalLedgerReader.isDetails(webView.url)) {
                let result = try? await webView.callAsyncJavaScript(
                    "return window.__tokenBarReadWorkBuddyLedger?.(asOf, canOpenDetails) ?? null",
                    arguments: [
                        "asOf": asOf.timeIntervalSince1970 * 1_000,
                        "canOpenDetails": ContinuousClock.now >= started + .seconds(5),
                    ], in: nil, contentWorld: .page)
                try Task.checkCancellation()
                guard generation == self.generation else { throw CancellationError() }
                if let json = result as? String {
                    let observation = try JSONDecoder().decode(WorkBuddyPortalLedgerReader.Observation.self, from: Data(json.utf8))
                    if let ledger = observation.ledger(asOf: asOf) {
                        best = best?.merging(with: ledger) ?? ledger
                    }
                    if observation.needsLogin == true {
                        throw self.ledgerLoginError(asOf: asOf)
                    }
                    if observation.finished == true, let best { return best }
                    if !openedDetails, observation.opensDetails == true, Self.isPortal(webView.url) {
                        openedDetails = true
                        webView.load(URLRequest(url: WorkBuddyPortalLedgerReader.detailsURL,
                                                cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        guard generation == self.generation else { throw CancellationError() }
        if let best { return best }
        throw WorkBuddyQuotaServiceError.requestUnavailable
    }

    private func handlePortalError(_ error: WorkBuddyQuotaServiceError) -> WorkBuddyQuotaServiceError {
        if case .authorizationRequired = error {
            self.generation = UUID()
            UserDefaults.standard.removeObject(forKey: Self.enablementKey)
            UserDefaults.standard.removeObject(forKey: Self.scopeKey)
        }
        return error
    }

    private func configuration(observationScript: String? = nil) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = self.dataStore
        if let observationScript {
            configuration.userContentController.addUserScript(WKUserScript(
                source: observationScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        return configuration
    }

    private func makeWindow(for webView: WKWebView, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.delegate = self
        return window
    }

    private static func portalRequest() -> URLRequest {
        URLRequest(url: Self.portalURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    }

    static func isPortal(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.host == Self.portalHost, url.port == nil || url.port == 443 else {
            return false
        }
        return url.path == Self.portalURL.path || url.path == Self.portalURL.path + "/"
    }

    fileprivate static func isLogin(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host, Self.loginHosts.contains(host),
              url.port == nil || url.port == 443
        else { return false }
        return host != Self.portalHost || url.path.hasPrefix("/login")
    }

    private static func allowsLoginNavigation(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host,
              url.port == nil || url.port == 443
        else { return false }
        return Self.loginHosts.contains(host)
    }
}

extension WorkBuddyAccountConnection: NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if let webView = window.contentView as? WKWebView {
            webView.stopLoading()
            self.popupWindows.removeValue(forKey: ObjectIdentifier(webView))
        }
        guard window == self.loginWindow else { return }
        self.loginWindow = nil
        for popup in Array(self.popupWindows.values) { popup.close() }
        NotificationCenter.default.post(name: .workBuddyAccountAuthorizationChanged, object: self)
    }

    public func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false { return .allow }
        return Self.allowsLoginNavigation(navigationAction.request.url) ? .allow : .cancel
    }

    public func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let requestURL = navigationAction.request.url
        guard Self.allowsLoginNavigation(requestURL) || requestURL?.absoluteString == "about:blank" else {
            return nil
        }
        let popup = WKWebView(frame: .zero, configuration: configuration)
        popup.navigationDelegate = self
        popup.uiDelegate = self
        let window = self.makeWindow(for: popup, size: NSSize(width: 700, height: 720))
        window.title = "WorkBuddy 官网授权"
        self.popupWindows[ObjectIdentifier(popup)] = window
        window.center()
        window.makeKeyAndOrderFront(nil)
        return popup
    }

    public func webViewDidClose(_ webView: WKWebView) {
        self.popupWindows[ObjectIdentifier(webView)]?.close()
    }
}

@MainActor
private final class WorkBuddyPortalNavigation: NSObject, WKNavigationDelegate {
    private let allowsLedgerDetails: Bool
    private(set) var error: WorkBuddyQuotaServiceError?

    init(allowsLedgerDetails: Bool = false) {
        self.allowsLedgerDetails = allowsLedgerDetails
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false { return .allow }
        let url = navigationAction.request.url
        if WorkBuddyAccountConnection.isPortal(url)
            || (self.allowsLedgerDetails && WorkBuddyPortalLedgerReader.isDetails(url)) {
            return .allow
        }
        self.error = WorkBuddyAccountConnection.isLogin(url) ? .authorizationRequired : .requestUnavailable
        return .cancel
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.error = self.error ?? .requestUnavailable
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.error = self.error ?? .requestUnavailable
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        self.error = .requestUnavailable
    }
}

private struct WorkBuddyPortalObservation: Decodable {
    let summary: WorkBuddyPortalSummary?
    let needsLogin: Bool
    let invalidResponse: Bool
}

extension WorkBuddyAccountConnection {
    // Read the site's own authenticated billing response. Keep authentication and the full
    // response in WebKit, and pass only the billing fields needed by TokenBar to Swift.
    static let creditScript = #"""
    (() => {
      const origin = "https://www.workbuddy.cn";
      const portalPath = "\#(WorkBuddyAccountConnection.portalURL.path)";
      const path = "/billing/meter/get-user-resource-summary";
      function isPortal() {
        return location.origin === origin && (location.pathname === portalPath || location.pathname === portalPath + "/");
      }
      if (!isPortal()) return;

      let summary = null;
      let needsLogin = false;
      let invalidResponse = false;

      function isSummary(url) {
        try {
          const target = new URL(url, origin);
          return target.origin === origin && target.pathname === path;
        } catch {
          return false;
        }
      }

      function count(value) {
        if (typeof value === "string") {
          const text = value.trim();
          if (!/^\d+(?:\.\d+)?$|^\d{1,3}(?:,\d{3})+(?:\.\d+)?$/.test(text)) return null;
          value = Number(text.replaceAll(",", ""));
        }
        return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : null;
      }

      function observe(status, body) {
        if (!isPortal()) return;
        const code = body?.code;
        if (status === 401 || status === 403 || [401, 403, "401", "403"].includes(code)) {
          needsLogin = true;
          summary = null;
          return;
        }
        if (status !== 200 || (code != null && code !== 0 && code !== "0")) return;

        const data = body?.data;
        if (!data || typeof data !== "object") return;
        const remaining = count(data.TotalCredits);
        const hasPackages = Array.isArray(data.Packages) &&
          data.Packages.length > 0 && data.Packages.every(item => count(item?.CycleRemainCapacity) !== null);
        if (remaining === null && !hasPackages) {
          invalidResponse = true;
          return;
        }

        const groups = Array.isArray(data.CreditGroups) ? data.CreditGroups.flatMap(item => {
          const kind = item?.Kind;
          const remaining = count(item?.CycleRemainCapacity);
          return typeof kind === "string" && /^[a-z_]{1,40}$/.test(kind) && remaining !== null
            ? [{kind, remaining}]
            : [];
        }) : [];

        summary = {
          remaining,
          groups,
          plan: typeof data.SubscriptionPackageName === "string" ? data.SubscriptionPackageName.slice(0, 48) : null,
        };
        needsLogin = false;
        invalidResponse = false;
      }

      const xhrOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(method, url, ...options) {
        if (String(method).toUpperCase() === "POST" && isSummary(url)) {
          this.addEventListener("load", () => {
            if (!this.responseURL || !isSummary(this.responseURL)) return;
            try {
              const body = this.responseType === "json" ? this.response : JSON.parse(this.responseText);
              observe(this.status, body);
            } catch {
              observe(this.status, null);
            }
          }, {once: true});
        }
        return xhrOpen.call(this, method, url, ...options);
      };

      const nativeFetch = window.fetch;
      window.fetch = function(input, options) {
        const method = options?.method ?? (input instanceof Request ? input.method : "GET");
        const url = input instanceof Request ? input.url : input;
        const request = nativeFetch.apply(this, arguments);
        if (String(method).toUpperCase() === "POST" && isSummary(url)) {
          void request.then(response => {
            if (!response.url || !isSummary(response.url)) return;
            return response.clone().json().then(
              body => observe(response.status, body),
              () => observe(response.status, null));
          }).catch(() => {});
        }
        return request;
      };

      function text(element, selector) {
        return element?.querySelector(selector)?.textContent?.trim().slice(0, 100) || null;
      }

      window.__tokenBarReadWorkBuddyCredits = () => {
        if (!isPortal()) return null;
        if (!summary) {
          const loginDialog = Array.from(document.querySelectorAll('[role="dialog"]'))
            .some(dialog => dialog.getClientRects().length > 0 && !dialog.closest('[hidden], [aria-hidden="true"]')
            && getComputedStyle(dialog).visibility === "visible" && /微信扫码登录|扫码登录|登录 WorkBuddy/.test(dialog.textContent ?? ""));
          return JSON.stringify({summary: null, needsLogin: needsLogin || loginDialog, invalidResponse});
        }

        const labels = new Set(["套餐基础积分", "套餐赠送积分", "平台奖励积分", "购买积分"]);
        const totals = document.querySelector(".credits-usage__totals");
        const rows = Array.from(document.querySelectorAll(".credits-usage__quota-item"));
        const displayedGroups = Array.from(totals?.querySelectorAll(".credits-usage__totals-col") ?? []).flatMap(row => {
          const name = text(row, ".credits-usage__totals-col-label");
          if (!labels.has(name)) return [];
          const detail = rows.find(item => text(item, ".credits-usage__quota-item-name") === name);
          return [{
            name,
            date: text(detail, ".credits-usage__quota-item-time"),
            remaining: count(text(row, ".credits-usage__totals-col-value")),
          }];
        });
        return JSON.stringify({
          summary: {
            ...summary,
            displayedRemaining: count(text(totals, ".credits-usage__totals-value")),
            displayedGroups,
            displayedPlan: text(document, ".credits-usage__plan-name"),
          },
          needsLogin: false,
          invalidResponse: false,
        });
      };
    })();
    """#
}

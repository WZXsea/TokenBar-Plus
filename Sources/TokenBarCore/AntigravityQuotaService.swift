import Foundation
import Darwin

public enum AntigravityQuotaServiceError: LocalizedError, Sendable {
    case logUnavailable
    case serverUnavailable
    case quotaAuthenticationUnavailable
    case requestFailed(String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .logUnavailable:
            "Antigravity 本地日志缺失。请先启动一次 Antigravity。"
        case .serverUnavailable:
            "Antigravity 本地语言服务器已停止。请打开 Antigravity 以刷新额度。"
        case .quotaAuthenticationUnavailable:
            "Antigravity 正在运行，但额度查询缺少本地校验信息。"
        case let .requestFailed(message):
            "Antigravity 本地语言服务器拒绝了额度请求：\(message)"
        case .invalidResponse:
            "Antigravity 返回的额度数据解析失败。"
        }
    }
}

/// Reads the quota summary Antigravity's own language server serves on loopback.
///
/// Current desktop builds register their Hub under the user's Antigravity directory.
/// Older builds advertise the HTTP port in the log and pass the token on startup.
public struct AntigravityQuotaService: QuotaProviding, Sendable {
    public let platform = TokenPlatform.antigravity

    private static let quotaPath =
        "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"

    private let loadMainLog: @Sendable () throws -> Data
    private let loadServerLog: @Sendable () throws -> Data
    private let loadServerArguments: @Sendable (Int) async throws -> Data
    private let loadDesktopHubs: @Sendable () -> [DesktopHub]
    private let validateDesktopHub: @Sendable (DesktopHub) async throws -> Void
    private let loadCLIQuota: @Sendable () -> Data?
    private let send: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let now: @Sendable () -> Date

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let logDirectory = Self.logDirectory(environment: environment)
        self.loadMainLog = {
            try Self.loadLog(at: logDirectory.appendingPathComponent("main.log"))
        }
        self.loadServerLog = {
            try Self.loadLog(at: logDirectory.appendingPathComponent("language_server.log"))
        }
        self.loadServerArguments = { port in
            try await Self.readServerArguments(port: port, environment: environment)
        }
        let hubDirectory = Self.homeDirectory(environment: environment)
            .appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
        self.loadDesktopHubs = { Self.desktopHubs(in: hubDirectory) }
        self.validateDesktopHub = { hub in
            _ = try await Self.readServerArguments(
                port: hub.httpPort, expectedPID: hub.pid, environment: environment)
        }
        let cliQuotaFile = QuotaSnapshotCache.defaultURL().deletingLastPathComponent()
            .appendingPathComponent("antigravity-cli-quota.json", isDirectory: false)
        self.loadCLIQuota = { try? Data(contentsOf: cliQuotaFile) }
        self.send = { request in
            try await URLSession.shared.data(for: request, delegate: AntigravityLocalRequestDelegate())
        }
        self.now = Date.init
    }

    init(
        loadMainLog: @escaping @Sendable () throws -> Data,
        loadServerLog: @escaping @Sendable () throws -> Data,
        loadServerArguments: @escaping @Sendable (Int) async throws -> Data,
        send: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
        loadDesktopHubs: @escaping @Sendable () -> [DesktopHub] = { [] },
        validateDesktopHub: @escaping @Sendable (DesktopHub) async throws -> Void = { _ in
            throw AntigravityQuotaServiceError.serverUnavailable
        },
        loadCLIQuota: @escaping @Sendable () -> Data? = { nil },
        now: @escaping @Sendable () -> Date = Date.init)
    {
        self.loadMainLog = loadMainLog
        self.loadServerLog = loadServerLog
        self.loadServerArguments = loadServerArguments
        self.loadDesktopHubs = loadDesktopHubs
        self.validateDesktopHub = validateDesktopHub
        self.loadCLIQuota = loadCLIQuota
        self.send = send
        self.now = now
    }

    public func fetchQuota() async throws -> QuotaSnapshot {
        do {
            return try await self.fetchDesktopQuota()
        } catch {
            try Task.checkCancellation()
            if let data = self.loadCLIQuota(),
               let snapshot = AntigravityCLIQuotaSnapshot.decode(data, now: self.now())
            {
                return snapshot
            }
            throw error
        }
    }

    private func fetchDesktopQuota() async throws -> QuotaSnapshot {
        var hubError: Error?
        for hub in self.loadDesktopHubs() {
            try Task.checkCancellation()
            do {
                try await self.validateDesktopHub(hub)
                return try await self.requestQuota(port: hub.httpPort, token: hub.csrfToken)
            } catch {
                try Task.checkCancellation()
                hubError = hubError ?? error
            }
        }
        do {
            return try await self.fetchLegacyDesktopQuota()
        } catch {
            try Task.checkCancellation()
            throw hubError ?? error
        }
    }

    private func fetchLegacyDesktopQuota() async throws -> QuotaSnapshot {
        let serverLog = try self.loadServerLog()
        guard let port = Self.latestHTTPPort(in: serverLog) else {
            throw AntigravityQuotaServiceError.serverUnavailable
        }
        let arguments = try await self.loadServerArguments(port)
        let token = try Self.latestCSRFToken(in: arguments) ?? Self.latestCSRFToken(in: self.loadMainLog())
        guard let token else {
            throw AntigravityQuotaServiceError.quotaAuthenticationUnavailable
        }
        return try await self.requestQuota(port: port, token: token)
    }

    private func requestQuota(port: Int, token: String) async throws -> QuotaSnapshot {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(Self.quotaPath)") else {
            throw AntigravityQuotaServiceError.serverUnavailable
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(token, forHTTPHeaderField: "x-codeium-csrf-token")
        request.httpBody = Data("{}".utf8)

        let data: Data
        do {
            let (body, response) = try await self.send(request)
            guard let response = response as? HTTPURLResponse else {
                throw AntigravityQuotaServiceError.invalidResponse
            }
            guard response.statusCode == 200 else {
                throw AntigravityQuotaServiceError.requestFailed(
                    Self.failureMessage(status: response.statusCode, body: body))
            }
            data = body
        } catch let error as AntigravityQuotaServiceError {
            throw error
        } catch {
            throw AntigravityQuotaServiceError.serverUnavailable
        }

        guard let summary = try? JSONDecoder().decode(QuotaSummary.self, from: data),
              let group = Self.mostConstrainedGroup(in: summary.response.groups)
        else {
            throw AntigravityQuotaServiceError.invalidResponse
        }
        return QuotaSnapshot(
            session: Self.window(in: group, window: "5h", minutes: 300),
            weekly: Self.window(in: group, window: "weekly", minutes: 7 * 24 * 60),
            resetCredits: nil,
            updatedAt: self.now(),
            origin: .liveProvider,
            planType: await self.fetchPlan(using: request))
    }

    private func fetchPlan(using quotaRequest: URLRequest) async -> String? {
        var request = quotaRequest
        request.url = quotaRequest.url?.deletingLastPathComponent().appendingPathComponent("GetUserStatus")
        request.timeoutInterval = 2
        guard let (body, response) = try? await self.send(request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let status = try? JSONDecoder().decode(UserStatusResponse.self, from: body),
              let name = status.userStatus.userTier?.name?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        return name
    }

    /// Antigravity meters Gemini and third-party models as separate pools. Only
    /// one fits a provider tab, so report the pool that runs out first and keep
    /// both of its windows so the two rows describe the same pool.
    static func mostConstrainedGroup(in groups: [QuotaGroup]) -> QuotaGroup? {
        groups
            .filter { group in !group.buckets.isEmpty }
            .min { left, right in
                Self.lowestRemainingFraction(left) < Self.lowestRemainingFraction(right)
            }
    }

    private static func lowestRemainingFraction(_ group: QuotaGroup) -> Double {
        group.buckets.map(\.remainingFraction).min() ?? 1
    }

    private static func window(
        in group: QuotaGroup,
        window: String,
        minutes: Int) -> QuotaWindowSnapshot?
    {
        guard let bucket = group.buckets.first(where: { $0.window == window }) else {
            return nil
        }
        let remaining = min(max(bucket.remainingFraction, 0), 1)
        return QuotaWindowSnapshot(
            usedPercent: (1 - remaining) * 100,
            windowMinutes: minutes,
            resetsAt: bucket.resetTime.flatMap(Self.parseDate))
    }

    /// Older IDE builds put the same flag in their main log.
    static func latestCSRFToken(in log: Data) -> String? {
        Self.lastMatch(in: log, pattern: "(?:^|\\s)--csrf_token(?:=|[ \\t]+)([0-9a-fA-F-]{36})(?=\\s|$)")
            .flatMap { UUID(uuidString: $0) == nil ? nil : $0 }
    }

    struct DesktopHub: Decodable, Sendable {
        let pid: Int32
        let httpPort: Int
        let csrfToken: String
    }

    static func desktopHubs(in directory: URL) -> [DesktopHub] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)) ?? []
        let hubs = files.compactMap { file -> (hub: DesktopHub, modifiedAt: Date)? in
            guard file.lastPathComponent.hasPrefix("hub_"), file.pathExtension == "json",
                  let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let data = try? Data(contentsOf: file),
                  let hub = try? JSONDecoder().decode(DesktopHub.self, from: data),
                  hub.pid > 0, (1 ... 65_535).contains(hub.httpPort), !hub.csrfToken.isEmpty
            else { return nil }
            return (hub, values.contentModificationDate ?? .distantPast)
        }
        return hubs.sorted { $0.modifiedAt > $1.modifiedAt }.map(\.hub)
    }

    private static func readServerArguments(
        port: Int, expectedPID: Int32? = nil, environment: [String: String]
    ) async throws -> Data {
        do {
            let listener = try await ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/usr/sbin/lsof"),
                arguments: ["-nP", "-a", "-iTCP@127.0.0.1:\(port)", "-sTCP:LISTEN", "-Fpn"],
                environment: environment, timeout: 2, maximumOutputBytes: 16_384)
            let fields = String(decoding: listener.stdout, as: UTF8.self).split(whereSeparator: \.isNewline)
            let owners = fields.filter { $0.hasPrefix("p") }
            // A stale registration can point at a port that has been reused.
            guard owners.count == 1, let owner = owners.first, let pid = Int32(owner.dropFirst()),
                  expectedPID == nil || expectedPID == pid,
                  fields.contains("n127.0.0.1:\(port)"), Self.isAntigravityServer(pid)
            else {
                throw AntigravityQuotaServiceError.serverUnavailable
            }
            let process = try await ProcessRunner.run(
                executableURL: URL(fileURLWithPath: "/bin/ps"),
                arguments: ["-ww", "-p", String(pid), "-o", "uid=", "-o", "command="],
                environment: environment, timeout: 2, maximumOutputBytes: 16_384)
            let processInfo = String(decoding: process.stdout, as: UTF8.self)
                .split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard processInfo.count == 2, UInt32(processInfo[0]) == getuid() else {
                throw AntigravityQuotaServiceError.serverUnavailable
            }
            return Data(processInfo[1].utf8)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AntigravityQuotaServiceError.serverUnavailable
        }
    }

    private static func isAntigravityServer(_ pid: Int32) -> Bool {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        let executable = URL(fileURLWithPath: String(
            decoding: path.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self))
        let serverNames = ["language_server", "language_server_macos_arm", "language_server_macos_x64"]
        guard serverNames.contains(executable.lastPathComponent),
              executable.pathComponents.dropLast().suffix(3).elementsEqual(["Contents", "Resources", "bin"])
        else { return false }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return Bundle(url: app)?.bundleIdentifier == "com.google.antigravity"
    }

    static func latestHTTPPort(in log: Data) -> Int? {
        Self.lastMatch(
            in: log,
            pattern: "listening on random port at ([0-9]{1,5}) for HTTP\\b")
            .flatMap(Int.init)
            .flatMap { (1 ... 65_535).contains($0) ? $0 : nil }
    }

    private static func lastMatch(in log: Data, pattern: String) -> String? {
        guard let text = String(data: log, encoding: .utf8),
              let expression = try? NSRegularExpression(pattern: pattern)
        else {
            return nil
        }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = expression.matches(in: text, range: range).last,
              let captured = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[captured])
    }

    private static func failureMessage(status: Int, body: Data) -> String {
        let detail = String(data: body.prefix(200), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let detail, !detail.isEmpty else { return "HTTP \(status)" }
        return "HTTP \(status): \(detail)"
    }

    private static func loadLog(at url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw AntigravityQuotaServiceError.logUnavailable
        }
    }

    private static func logDirectory(environment: [String: String]) -> URL {
        if let configured = environment["ANTIGRAVITY_LOG_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !configured.isEmpty
        {
            return URL(fileURLWithPath: configured, isDirectory: true)
        }
        return Self.homeDirectory(environment: environment)
            .appendingPathComponent("Library/Logs/Antigravity", isDirectory: true)
    }

    private static func homeDirectory(environment: [String: String]) -> URL {
        let home = environment["HOME"].flatMap { value -> String? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } ?? FileManager.default.homeDirectoryForCurrentUser.path
        return URL(fileURLWithPath: home, isDirectory: true)
    }

    private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

private final class AntigravityLocalRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        // Keep the language server's local credential on the verified loopback endpoint.
        nil
    }
}

extension AntigravityQuotaService {
    struct UserStatusResponse: Decodable {
        let userStatus: UserStatus

        struct UserStatus: Decodable {
            let userTier: UserTier?
        }

        struct UserTier: Decodable {
            let name: String?
        }
    }

    struct QuotaSummary: Decodable {
        let response: QuotaResponse
    }

    struct QuotaResponse: Decodable {
        let groups: [QuotaGroup]
    }

    struct QuotaGroup: Decodable {
        let displayName: String?
        let buckets: [QuotaBucket]
    }

    struct QuotaBucket: Decodable {
        let bucketId: String?
        let window: String?
        let remainingFraction: Double
        let resetTime: String?
    }
}

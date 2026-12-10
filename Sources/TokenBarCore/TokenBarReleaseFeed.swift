import Darwin
import Foundation

public struct TokenBarRelease: Equatable, Sendable {
    public let tag: String
    public let notes: String
    public let pageURL: URL
    public let downloadURL: URL?

    public init(tag: String, notes: String, pageURL: URL, downloadURL: URL?) {
        self.tag = tag
        self.notes = notes
        self.pageURL = pageURL
        self.downloadURL = downloadURL
    }
}

public protocol TokenBarReleaseChecking: Sendable {
    func newerRelease(than installedTag: String) async throws -> TokenBarRelease?
}

public struct TokenBarReleaseFeed: TokenBarReleaseChecking {
    private static let owner = "WZXsea"
    private static let repository = "TokenBar-Plus"
    private let architecture: MacArchitecture
    private let fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    public init() {
        self.init(architecture: .current) { request in
            try await URLSession.shared.data(for: request)
        }
    }

    init(
        architecture: MacArchitecture,
        fetch: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
    ) {
        self.architecture = architecture
        self.fetch = fetch
    }

    public func newerRelease(than installedTag: String) async throws -> TokenBarRelease? {
        guard let installed = ReleaseVersion(installedTag) else {
            throw FeedError.invalidInstalledVersion
        }

        var newest: (version: ReleaseVersion, release: TokenBarRelease)?
        for page in 1...10 {
            let url = URL(string: "https://api.github.com/repos/\(Self.owner)/\(Self.repository)/releases?per_page=100&page=\(page)")!
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

            let (data, response) = try await self.fetch(request)
            guard let http = response as? HTTPURLResponse, http.url == url else {
                throw FeedError.invalidResponse
            }
            guard http.statusCode == 200 else {
                throw FeedError.httpStatus(http.statusCode)
            }

            for entry in try JSONDecoder().decode([GitHubRelease].self, from: data) {
                guard !entry.draft,
                      let version = ReleaseVersion(entry.tag),
                      version > (newest?.version ?? installed),
                      let pageURL = Self.repositoryURL(entry.page, releasePath: ["tag", entry.tag])
                else {
                    continue
                }
                newest = (version, TokenBarRelease(
                    tag: entry.tag,
                    notes: entry.body ?? "",
                    pageURL: pageURL,
                    downloadURL: self.downloadURL(for: entry)))
            }

            // Keep requests on the configured repository while using GitHub's pagination signal.
            let links = http.value(forHTTPHeaderField: "Link") ?? ""
            if !links.contains("rel=\"next\"") {
                return newest?.release
            }
        }
        throw FeedError.paginationLimit
    }

    private func downloadURL(for entry: GitHubRelease) -> URL? {
        let packages = entry.assets.compactMap { asset -> (rank: Int, url: URL)? in
            guard asset.state == "uploaded",
                  let package = asset.name.lowercased().wholeMatch(
                      of: #/tokenbar-[0-9a-z_.+-]+-macos-(arm64|x86_64|universal2?)\.(dmg|zip)/#),
                  let url = Self.repositoryURL(asset.download, releasePath: ["download", entry.tag, asset.name])
            else {
                return nil
            }

            let native = package.1 == self.architecture.rawValue
            guard native || package.1.hasPrefix("universal") else { return nil }
            let formatRank = package.2 == "dmg" ? 0 : 2
            return (formatRank + (native ? 0 : 1), url)
        }
        return packages.min { ($0.rank, $0.url.absoluteString) < ($1.rank, $1.url.absoluteString) }?.url
    }

    private static func repositoryURL(_ value: String, releasePath: [String]) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https", components.host?.lowercased() == "github.com",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil
        else {
            return nil
        }
        let path = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.removingPercentEncoding }
        guard path.count == 4 + releasePath.count, path[0] == "",
              path[1]?.lowercased() == Self.owner.lowercased(),
              path[2]?.lowercased() == Self.repository.lowercased(),
              path[3] == "releases", Array(path.dropFirst(4)) == releasePath.map(Optional.some)
        else {
            return nil
        }
        return components.url
    }

    enum MacArchitecture: String, Sendable {
        case arm64, x86_64

        static var current: Self {
            #if arch(arm64)
            return .arm64
            #else
            var translated: Int32 = 0
            var size = MemoryLayout<Int32>.size
            let result = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
            return result == 0 && translated == 1 ? .arm64 : .x86_64
            #endif
        }
    }

    enum FeedError: LocalizedError, Equatable {
        case invalidInstalledVersion
        case invalidResponse
        case httpStatus(Int)
        case paginationLimit

        var errorDescription: String? {
            switch self {
            case .invalidInstalledVersion: "无法识别当前安装版本。"
            case .invalidResponse: "GitHub 发布源返回了无法识别的响应。"
            case .httpStatus(let status): "GitHub 发布源请求失败（HTTP \(status)）。"
            case .paginationLimit: "GitHub 发布列表超过了单次检查可读取的范围。"
            }
        }
    }

    private struct GitHubRelease: Decodable {
        let tag: String
        let page: String
        let draft: Bool
        let body: String?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tag = "tag_name"
            case page = "html_url"
            case draft, body, assets
        }

        struct Asset: Decodable {
            let name: String
            let state: String
            let download: String

            enum CodingKeys: String, CodingKey {
                case name, state
                case download = "browser_download_url"
            }
        }
    }
}

private struct ReleaseVersion: Comparable {
    let numbers: [Substring]
    let prerelease: [Substring]

    init?(_ tag: String) {
        guard let match = tag.wholeMatch(
            of: #/v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?/#)
        else {
            return nil
        }
        self.numbers = [match.1, match.2, match.3]
        self.prerelease = match.4?.split(separator: ".") ?? []
        guard !self.prerelease.contains(where: {
            $0.count > 1 && $0.first == "0" && $0.allSatisfy(\.isNumber)
        }) else {
            return nil
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for (left, right) in zip(lhs.numbers, rhs.numbers) where left != right {
            return Self.numericLess(left, right)
        }

        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty {
            return !lhs.prerelease.isEmpty && rhs.prerelease.isEmpty
        }
        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            switch (left.allSatisfy(\.isNumber), right.allSatisfy(\.isNumber)) {
            case (true, true): return Self.numericLess(left, right)
            case (true, false): return true
            case (false, true): return false
            case (false, false): return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func numericLess(_ lhs: Substring, _ rhs: Substring) -> Bool {
        lhs.count == rhs.count ? lhs < rhs : lhs.count < rhs.count
    }
}

import Foundation
import Testing
@testable import TokenBarCore

struct TokenBarReleaseFeedTests {
    private static let releases = "https://github.com/WZXsea/TokenBar-Plus/releases"

    @Test("detects the published preview and prefers its macOS DMG")
    func selectsPublishedPreview() async throws {
        let tag = "v0.1.1-plus.1"
        let name = "TokenBar-Plus-\(tag)-macos-arm64.dmg"
        let feed = try self.feed([
            self.release(tag, notes: "性能优化预览版", assets: [
                self.asset("SHA256SUMS.txt", in: tag),
                self.asset("TokenBar-Plus-\(tag)-macos-arm64.zip", in: tag),
                self.asset(name, in: tag),
            ]),
            self.release("v0.1.0-plus.1"),
        ])

        #expect(try await feed.newerRelease(than: "v0.1.0-plus.1") == TokenBarRelease(
            tag: tag,
            notes: "性能优化预览版",
            pageURL: URL(string: "\(Self.releases)/tag/\(tag)")!,
            downloadURL: URL(string: "\(Self.releases)/download/\(tag)/\(name)")!))
        #expect(try await feed.newerRelease(than: tag) == nil)
        #expect(try await feed.newerRelease(than: "0.1.2") == nil)
    }

    @Test("selects the highest numeric version from unsorted public entries")
    func selectsHighestVersion() async throws {
        let feed = try self.feed([
            self.release("v0.1.9"),
            self.release("v0.1.10-plus.10"),
            self.release("v0.1.10-plus.3"),
            self.release("v0.1.10-plus.100", draft: true),
            self.release("v0.1.010"),
            self.release("v0.1.11-plus.01"),
            self.release("v0.1.11/other"),
        ])

        #expect(try await feed.newerRelease(than: "v0.1.10-plus.2")?.tag == "v0.1.10-plus.10")
        #expect(try await feed.newerRelease(than: "v0.1.10-plus.10+local.123") == nil)
        #expect(try await feed.newerRelease(than: "v0.1.10") == nil)
        #expect(try await feed.newerRelease(than: "v0.1.9")?.tag == "v0.1.10-plus.10")
    }

    @Test("compares prereleases using SemVer precedence")
    func comparesSemVer() async throws {
        let versions = [
            "v1.0.0-alpha", "v1.0.0-alpha.1", "v1.0.0-alpha.beta", "v1.0.0-beta",
            "v1.0.0-beta.2", "v1.0.0-beta.11", "v1.0.0-rc.1", "v1.0.0+release.13",
        ]
        for (installed, available) in zip(versions, versions.dropFirst()) {
            let feed = try self.feed([self.release(available)])
            #expect(try await feed.newerRelease(than: installed)?.tag == available)
        }
    }

    @Test("chooses a native package before a universal package in the same format")
    func selectsNativePackage() async throws {
        let tag = "v0.1.2-plus.1"
        let assets = [
            self.asset("TokenBar-\(tag)-macos-universal.dmg", in: tag),
            self.asset("TokenBar-Plus-\(tag)-macos-arm64.dmg", in: tag),
            self.asset("TokenBar-Plus-\(tag)-macos-x86_64.dmg", in: tag),
            self.asset("TokenBar-Plus-\(tag)-macos-arm64.zip", in: tag),
        ]
        let release = self.release(tag, assets: assets)
        let armFeed = try self.feed([release], architecture: .arm64)
        let intelFeed = try self.feed([release], architecture: .x86_64)

        #expect(try await armFeed.newerRelease(than: "0.1.1")?.downloadURL?.lastPathComponent
            == "TokenBar-Plus-\(tag)-macos-arm64.dmg")
        #expect(try await intelFeed.newerRelease(than: "0.1.1")?.downloadURL?.lastPathComponent
            == "TokenBar-Plus-\(tag)-macos-x86_64.dmg")
    }

    @Test("falls back to the next supported package and keeps the page without a compatible asset")
    func fallsBackForUnavailableArchitecture() async throws {
        let tag = "v0.1.2"
        let otherArchitecture = self.asset("TokenBar-Plus-\(tag)-macos-x86_64.dmg", in: tag)
        let nativeZip = self.asset("TokenBar-Plus-\(tag)-macos-arm64.zip", in: tag)
        let universalDMG = self.asset("TokenBar-\(tag)-macos-universal.dmg", in: tag)
        let notUploaded = self.asset("TokenBar-Plus-\(tag)-macos-arm64.dmg", in: tag, state: "starter")
        let linuxZip = self.asset("TokenBar-Plus-\(tag)-linux-arm64.zip", in: tag)
        let withUniversal = try self.feed([self.release(tag, assets: [otherArchitecture, nativeZip, universalDMG])])
        let withZip = try self.feed([self.release(tag, assets: [otherArchitecture, nativeZip, notUploaded])])
        let withoutPackage = try self.feed([self.release(tag, assets: [otherArchitecture, linuxZip])])

        #expect(try await withUniversal.newerRelease(than: "0.1.1")?.downloadURL?.lastPathComponent
            == "TokenBar-\(tag)-macos-universal.dmg")
        #expect(try await withZip.newerRelease(than: "0.1.1")?.downloadURL?.lastPathComponent
            == "TokenBar-Plus-\(tag)-macos-arm64.zip")
        let release = try #require(await withoutPackage.newerRelease(than: "0.1.1"))
        #expect(release.pageURL.absoluteString == "\(Self.releases)/tag/\(tag)")
        #expect(release.downloadURL == nil)
    }

    @Test("accepts only HTTPS release and asset links from the configured repository and tag")
    func validatesRepositoryURLs() async throws {
        let tag = "v0.1.2"
        let name = "TokenBar-Plus-\(tag)-macos-arm64.dmg"
        let feed = try self.feed([
            self.release("v2.0.0", page: "https://github.com/other/TokenBar-Plus/releases/tag/v2.0.0"),
            self.release("v1.0.0", page: "\(Self.releases)/tag/v1.0.1"),
            self.release(tag, assets: [
                self.asset(name, in: tag, url: "\(Self.releases)/download/v0.1.1/\(name)"),
                self.asset(name, in: tag, url: "http://github.com/WZXsea/TokenBar-Plus/releases/download/\(tag)/\(name)"),
                self.asset(name, in: tag, url: "\(Self.releases)/download/\(tag)/different.dmg"),
                self.asset(name, in: tag, url: "\(Self.releases)/download/\(tag)/\(name)?redirect=1"),
                self.asset(name, in: tag, url: "https://github.com.invalid/WZXsea/TokenBar-Plus/releases/download/\(tag)/\(name)"),
            ]),
        ])

        let release = try #require(await feed.newerRelease(than: "0.1.1"))
        #expect(release.tag == tag)
        #expect(release.downloadURL == nil)
    }

    @Test("checks later API pages without requesting the URLs embedded in Link headers")
    func checksLaterPages() async throws {
        let first = try JSONSerialization.data(withJSONObject: [self.release("v2.0.0")])
        let second = try JSONSerialization.data(withJSONObject: [self.release("v10.0.0")])
        let feed = TokenBarReleaseFeed(architecture: .arm64) { request in
            let url = try #require(request.url)
            #expect(url.host == "api.github.com")
            #expect(url.path == "/repos/WZXsea/TokenBar-Plus/releases")
            if url.query == "per_page=100&page=1" {
                return (first, HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil,
                    headerFields: ["Link": #"<https://untrusted.example/page/2>; rel="next""#])!)
            }
            #expect(url.query == "per_page=100&page=2")
            return (second, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        #expect(try await feed.newerRelease(than: "0.1.1")?.tag == "v10.0.0")
    }

    @Test("reports HTTP, decoding, and invalid installed version failures")
    func reportsFailures() async throws {
        let rateLimited = try self.feed([], status: 403)
        let invalidData = TokenBarReleaseFeed(architecture: .arm64) { request in
            let url = try #require(request.url)
            return (Data("{}".utf8), HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        await #expect(throws: TokenBarReleaseFeed.FeedError.httpStatus(403)) {
            try await rateLimited.newerRelease(than: "0.1.1")
        }
        await #expect(throws: DecodingError.self) {
            try await invalidData.newerRelease(than: "0.1.1")
        }
        await #expect(throws: TokenBarReleaseFeed.FeedError.invalidInstalledVersion) {
            try await rateLimited.newerRelease(than: "")
        }
    }

    private func feed(
        _ entries: [[String: Any]], architecture: TokenBarReleaseFeed.MacArchitecture = .arm64, status: Int = 200
    ) throws -> TokenBarReleaseFeed {
        let data = try JSONSerialization.data(withJSONObject: entries)
        return TokenBarReleaseFeed(architecture: architecture) { request in
            let url = try #require(request.url)
            return (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func release(
        _ tag: String, draft: Bool = false, page: String? = nil, notes: String? = nil, assets: [[String: String]] = []
    ) -> [String: Any] {
        [
            "tag_name": tag,
            "draft": draft,
            "prerelease": tag.contains("-"),
            "html_url": page ?? "\(Self.releases)/tag/\(tag)",
            "body": notes as Any? ?? NSNull(),
            "assets": assets,
        ]
    }

    private func asset(_ name: String, in tag: String, url: String? = nil, state: String = "uploaded") -> [String: String] {
        ["name": name, "state": state, "browser_download_url": url ?? "\(Self.releases)/download/\(tag)/\(name)"]
    }
}

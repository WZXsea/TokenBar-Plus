import Foundation

/// WKWebView and WebView2 consume the same read-only portal observers.
enum WorkBuddyPortalScripts {
    private static let resources: Bundle? = {
        if let url = Bundle.main.url(forResource: "TokenBar_TokenBarCore", withExtension: "bundle") {
            return Bundle(url: url)
        }
        // An installed app must never fall through to SwiftPM's absolute developer build path.
        if Bundle.main.bundleURL.pathExtension == "app" { return nil }
        return Bundle.module
    }()

    static func load(_ name: String) -> String {
        guard let url = resources?.url(forResource: name, withExtension: "js") else { return "" }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

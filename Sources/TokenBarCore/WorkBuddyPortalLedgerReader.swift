import Foundation

@MainActor
enum WorkBuddyPortalLedgerReader {
    static let detailsURL = URL(string: "https://www.workbuddy.cn/profile/plans-usage#usage-detail")!

    static func isDetails(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host == detailsURL.host
            && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
            && url.path == detailsURL.path && url.query == nil && url.fragment == detailsURL.fragment
    }

    struct Observation: Decodable {
        struct Row: Decodable {
            let timestamp: Double
            let charged: Double
        }

        let rows: [Row]?
        let coveredFrom: Double?
        let coveredThrough: Double?
        let opensDetails: Bool?
        let finished: Bool?
        let needsLogin: Bool?

        func ledger(asOf: Date) -> WorkBuddyCreditLedger? {
            guard let rows, let coveredFrom, let coveredThrough, coveredFrom.isFinite, coveredThrough.isFinite else {
                return nil
            }
            let cutoff = min(asOf, Date(timeIntervalSince1970: coveredThrough / 1_000))
            let coveredFromDate = Date(timeIntervalSince1970: coveredFrom / 1_000)
            guard coveredFromDate <= cutoff else { return nil }
            let events = rows.map {
                WorkBuddyCreditEvent(at: Date(timeIntervalSince1970: $0.timestamp / 1_000), charged: $0.charged)
            }
            return WorkBuddyCreditLedger(asOf: cutoff, coveredFrom: coveredFromDate, events: events)
        }
    }

    // Observe responses from the normal portal controls. The browser sends every original request
    // unchanged. Only the timing and amount of WorkBuddy debits leave the page.
    static let script = WorkBuddyPortalScripts.load("workbuddy-ledger")
}

import Foundation
import Testing
@testable import TokenBarCore

struct AntigravityCLIQuotaSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("keeps both windows from the tightest Antigravity quota group")
    func selectsOneGroup() throws {
        let data = Data("""
        {
          "observed_at": 1700000000,
          "plan_tier": "Pro",
          "quota": {
            "gemini-weekly": {"remaining_fraction": 0.75, "reset_time": "2023-11-15T00:00:00Z"},
            "gemini-5h": {"remaining_fraction": 0.25, "reset_time": "2023-11-14T23:00:00.500Z"},
            "other-weekly": {"remaining_fraction": 0.50},
            "other-5h": {"remaining_fraction": 0.75}
          }
        }
        """.utf8)

        let snapshot = try #require(AntigravityCLIQuotaSnapshot.decode(data, now: self.now))
        #expect(snapshot.weekly?.remainingPercent == 75)
        #expect(snapshot.weekly?.resetsAt == Date(timeIntervalSince1970: 1_700_006_400))
        #expect(snapshot.session?.remainingPercent == 25)
        #expect(snapshot.session?.resetsAt == Date(timeIntervalSince1970: 1_700_002_800.5))
        #expect(snapshot.origin == .antigravityCLI)
        #expect(snapshot.planType == "Pro")
    }

    @Test("rejects stale and future Antigravity CLI samples")
    func rejectsOldOrFutureSamples() {
        let data = Data("""
        {"observed_at":1700000000,"quota":{"gemini-weekly":{"remaining_fraction":0.5}}}
        """.utf8)

        #expect(AntigravityCLIQuotaSnapshot.decode(data, now: self.now.addingTimeInterval(301)) == nil)
        #expect(AntigravityCLIQuotaSnapshot.decode(data, now: self.now.addingTimeInterval(-6)) == nil)
    }

    @Test("excludes expired, disabled, unknown, and missing percentage buckets")
    func filtersUnavailableBuckets() throws {
        let data = Data("""
        {
          "observed_at": 1700000000,
          "quota": {
            "gemini-weekly": {"remaining_fraction": 0},
            "gemini-5h": {"remaining_fraction": 0, "reset_time": "2023-11-14T22:13:20Z"},
            "other-weekly": {"remaining_fraction": 0, "disabled": true},
            "other-5h": {"remaining_amount": 125},
            "other-daily": {"remaining_fraction": 0}
          }
        }
        """.utf8)

        let snapshot = try #require(AntigravityCLIQuotaSnapshot.decode(data, now: self.now))
        #expect(snapshot.weekly?.remainingPercent == 0)
        #expect(snapshot.session == nil)
    }

    @Test("recognizes full CLI quota buckets with the unscheduled reset placeholder")
    func decodesFullBucketsWithEpochReset() throws {
        let data = Data("""
        {"observed_at":1700000000,"quota":{
          "3p-5h":{"remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"},
          "3p-weekly":{"remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z"}
        }}
        """.utf8)

        let snapshot = try #require(AntigravityCLIQuotaSnapshot.decode(data, now: self.now))
        #expect(snapshot.weekly?.remainingPercent == 100)
        #expect(snapshot.session?.remainingPercent == 100)
        #expect(snapshot.weekly?.resetsAt == nil)
        #expect(snapshot.session?.resetsAt == nil)
    }
}

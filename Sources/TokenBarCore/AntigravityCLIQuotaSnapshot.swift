import Foundation

enum AntigravityCLIQuotaSnapshot {
    private static let maxAge: TimeInterval = 5 * 60
    private static let maxFutureSkew: TimeInterval = 5

    static func decode(_ data: Data, now: Date) -> QuotaSnapshot? {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
        let observedAt = Date(timeIntervalSince1970: payload.observedAt)
        let age = now.timeIntervalSince(observedAt)
        guard (-self.maxFutureSkew ... self.maxAge).contains(age) else { return nil }

        var groups: [String: Group] = [:]
        for (id, bucket) in payload.quota {
            guard let separator = id.lastIndex(of: "-"),
                  separator != id.startIndex,
                  let period = Period(rawValue: String(id[id.index(after: separator)...])),
                  let window = bucket.snapshot(period: period, now: now)
            else { continue }
            let group = String(id[..<separator])
            switch period {
            case .session: groups[group, default: Group()].session = window
            case .weekly: groups[group, default: Group()].weekly = window
            }
        }
        guard let group = groups.min(by: { lhs, rhs in
            let left = lhs.value.lowestRemainingPercent
            let right = rhs.value.lowestRemainingPercent
            return left == right ? lhs.key < rhs.key : left < right
        })?.value else { return nil }

        let plan = payload.planTier?.trimmingCharacters(in: .whitespacesAndNewlines)
        return QuotaSnapshot(
            session: group.session,
            weekly: group.weekly,
            resetCredits: nil,
            updatedAt: observedAt,
            origin: .antigravityCLI,
            planType: plan?.isEmpty == false ? plan : nil)
    }

    private enum Period: String {
        case session = "5h"
        case weekly

        var minutes: Int { self == .session ? 5 * 60 : 7 * 24 * 60 }
    }

    private struct Group {
        var session: QuotaWindowSnapshot?
        var weekly: QuotaWindowSnapshot?

        var lowestRemainingPercent: Double {
            min(self.session?.remainingPercent ?? 100, self.weekly?.remainingPercent ?? 100)
        }
    }

    private struct Payload: Decodable {
        let observedAt: TimeInterval
        let planTier: String?
        let quota: [String: Bucket]

        enum CodingKeys: String, CodingKey {
            case observedAt = "observed_at"
            case planTier = "plan_tier"
            case quota
        }
    }

    private struct Bucket: Decodable {
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?

        enum CodingKeys: String, CodingKey {
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
            case disabled
        }

        func snapshot(period: Period, now: Date) -> QuotaWindowSnapshot? {
            guard self.disabled != true,
                  let fraction = self.remainingFraction,
                  (0 ... 1).contains(fraction)
            else { return nil }
            var resetsAt: Date?
            if let resetTime = self.resetTime {
                let fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                guard let reset = fractional.date(from: resetTime) ?? ISO8601DateFormatter().date(from: resetTime)
                else { return nil }
                if reset > now {
                    resetsAt = reset
                } else if reset.timeIntervalSince1970 != 0 || fraction != 1 {
                    return nil
                }
                // The CLI uses the Unix epoch for a full bucket with no scheduled reset.
            }
            return QuotaWindowSnapshot(
                usedPercent: (1 - fraction) * 100,
                windowMinutes: period.minutes,
                resetsAt: resetsAt)
        }
    }
}

import Foundation

public struct WorkBuddyCreditReading: Equatable, Sendable {
    public let balance: Double
    public let baseline: Double
    public let baselineAt: Date
    public let sampledAt: Date
    public let isCurrentDay: Bool
    public let timeZone: TimeZone

    public init(
        balance: Double,
        baseline: Double,
        baselineAt: Date,
        sampledAt: Date,
        isCurrentDay: Bool,
        timeZone: TimeZone)
    {
        self.balance = balance
        self.baseline = baseline
        self.baselineAt = baselineAt
        self.sampledAt = sampledAt
        self.isCurrentDay = isCurrentDay
        self.timeZone = timeZone
    }

    public var availableFraction: Double {
        guard self.baseline > 0 else { return self.balance > 0 ? 1 : 0 }
        return min(self.balance / self.baseline, 1)
    }

    public var spentFraction: Double {
        self.baseline > 0 ? 1 - self.availableFraction : 0
    }

    public var netChange: Double { self.balance - self.baseline }

    public func isDecrease(from previous: Self?) -> Bool {
        guard let previous else { return false }
        return self.isCurrentDay && previous.isCurrentDay
            && self.timeZone == previous.timeZone
            && self.baselineAt == previous.baselineAt && self.baseline == previous.baseline
            && self.sampledAt > previous.sampledAt && self.balance < previous.balance
    }
}

struct WorkBuddyCreditBaseline: Codable, Equatable, Sendable {
    let balance: Double
    let sampledAt: Date
    let statisticsTimeZone: TokenBarStatisticsTimeZone
    let timeZone: TimeZone
}

struct WorkBuddyCreditPacing {
    let statisticsTimeZone: TokenBarStatisticsTimeZone
    let timeZone: TimeZone

    func restoring(_ snapshot: QuotaSnapshot) -> QuotaSnapshot {
        var snapshot = snapshot
        snapshot.workBuddyCreditBaseline = snapshot.workBuddyCreditBaseline ?? self.baseline(for: snapshot)
        return snapshot
    }

    func recording(_ observation: QuotaSnapshot, after previous: QuotaSnapshot?) -> QuotaSnapshot? {
        guard let firstSample = self.baseline(for: observation),
              previous.map({ observation.updatedAt > $0.updatedAt }) ?? true
        else { return nil }
        var snapshot = observation
        let previousBaseline = previous?.workBuddyCreditBaseline
        snapshot.workBuddyCreditBaseline = previousBaseline.flatMap { baseline in
            self.matches(baseline, on: observation.updatedAt) ? baseline : nil
        } ?? firstSample
        return snapshot
    }

    func reading(for snapshot: QuotaSnapshot, at now: Date) -> WorkBuddyCreditReading? {
        guard let balance = snapshot.accountCredits?.remaining,
              let baseline = snapshot.workBuddyCreditBaseline
        else { return nil }
        return WorkBuddyCreditReading(
            balance: balance,
            baseline: baseline.balance,
            baselineAt: baseline.sampledAt,
            sampledAt: snapshot.updatedAt,
            isCurrentDay: snapshot.updatedAt <= now && self.matches(baseline, on: now),
            timeZone: baseline.timeZone)
    }

    private func baseline(for snapshot: QuotaSnapshot) -> WorkBuddyCreditBaseline? {
        guard let balance = snapshot.accountCredits?.remaining, balance.isFinite, balance >= 0 else {
            return nil
        }
        return WorkBuddyCreditBaseline(
            balance: balance,
            sampledAt: snapshot.updatedAt,
            statisticsTimeZone: self.statisticsTimeZone,
            timeZone: self.timeZone)
    }

    private func matches(_ baseline: WorkBuddyCreditBaseline, on date: Date) -> Bool {
        guard self.statisticsTimeZone == baseline.statisticsTimeZone, self.timeZone == baseline.timeZone else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = self.timeZone
        return calendar.isDate(baseline.sampledAt, inSameDayAs: date)
    }
}

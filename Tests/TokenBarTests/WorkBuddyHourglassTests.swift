import Foundation
import Testing
import TokenBarCore
@testable import TokenBar

struct WorkBuddyHourglassTests {
    private let anchor = Date(timeIntervalSince1970: 1_800_014_400)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test("Only posted charges contribute to the lower bulb and partial coverage remains visible")
    func chargeAndBalanceFill() {
        let sampledAt = self.anchor.addingTimeInterval(20)
        let complete = self.sample(800, amount: 200, sampledAt: sampledAt).frame
        #expect(complete.upper == 0.8 && complete.lower == 0.2 && !complete.partial)
        let partial = self.sample(800, amount: 200, sampledAt: sampledAt, coverage: .partial).frame
        #expect(partial.upper == 0.8 && partial.lower == 0.2 && partial.partial)
        let missing = self.sample(800, amount: nil, sampledAt: sampledAt).frame
        #expect(missing.upper == 1 && missing.lower == 0 && !missing.partial)
        let earlierDay = self.sample(800, amount: 200, sampledAt: sampledAt,
                                     chargeDate: self.anchor.addingTimeInterval(-86_400)).frame
        #expect(earlierDay == missing)
        #expect(self.sample(0, amount: 200, sampledAt: sampledAt).frame.lower == 1)
        #expect(self.sample(0, amount: 0, sampledAt: sampledAt).frame.upper == 0)
        let large = self.sample(.greatestFiniteMagnitude, amount: Double.greatestFiniteMagnitude / 2,
                                sampledAt: sampledAt, coverage: .partial).frame
        #expect(large.upper == 2.0 / 3 && large.lower == 1.0 / 3 && large.partial)
    }

    @Test("A new same-day charge matching the balance decrease moves sand during the open menu")
    func animationEligibility() {
        let previous = self.sample(3_531.82, amount: 468.18, sampledAt: self.anchor.addingTimeInterval(5))
        let received = self.anchor.addingTimeInterval(21)
        let sampledAt = self.anchor.addingTimeInterval(20)
        let incoming = self.sample(3_031.82, amount: 968.18, sampledAt: sampledAt)
        func transfer(to sample: WorkBuddyHourglassSample, menuOpenedAt: Date? = nil,
                      reduceMotion: Bool = false, at start: Date? = nil) -> WorkBuddyHourglassTransfer? {
            WorkBuddyHourglassTransfer(previous: previous, incoming: sample, menuOpenedAt: menuOpenedAt,
                                       reduceMotion: reduceMotion, start: start ?? received)
        }

        #expect(transfer(to: incoming, menuOpenedAt: self.anchor) != nil)
        #expect(transfer(to: incoming) == nil)
        #expect(transfer(to: incoming, menuOpenedAt: self.anchor, reduceMotion: true) == nil)
        #expect(transfer(to: incoming, menuOpenedAt: sampledAt) == nil)
        #expect(transfer(to: incoming, menuOpenedAt: received) == nil)
        #expect(transfer(to: incoming, menuOpenedAt: self.anchor,
                         at: received.addingTimeInterval(86_400)) == nil)
        #expect(transfer(to: incoming, menuOpenedAt: self.anchor, at: previous.reading.sampledAt) == nil)
        #expect(transfer(to: previous, menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_801, amount: 968.18, sampledAt: sampledAt), menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 468.18, sampledAt: sampledAt), menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 867.18, sampledAt: sampledAt), menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 968.18, sampledAt: sampledAt, coverage: .partial),
                         menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 968.18, sampledAt: previous.reading.sampledAt),
                         menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 968.18, sampledAt: sampledAt, currentDay: false),
                         menuOpenedAt: self.anchor) == nil)
        #expect(transfer(to: self.sample(3_031.82, amount: 968.18, sampledAt: sampledAt,
                                         baselineAt: previous.reading.sampledAt),
                         menuOpenedAt: self.anchor) == nil)
    }

    @Test("A matching ledger update can confirm a previously published balance change")
    func delayedLedgerConfirmsTransfer() throws {
        let previous = self.sample(800, amount: 200, sampledAt: self.anchor.addingTimeInterval(5))
        let sampledAt = self.anchor.addingTimeInterval(20)
        let balanceOnly = self.sample(700, amount: 200, sampledAt: sampledAt)
        let incoming = self.sample(700, amount: 300, sampledAt: sampledAt)
        let pending = WorkBuddyHourglassFlow.idle.observing(previous: previous, incoming: balanceOnly,
            menuOpenedAt: self.anchor, reduceMotion: false, start: sampledAt.addingTimeInterval(0.1))
        #expect(pending.transfer == nil)
        let start = sampledAt.addingTimeInterval(0.2)
        // A separate source palette publication repeats the balance and ledger sample.
        let sourcesUpdated = pending.observing(previous: balanceOnly, incoming: balanceOnly,
            menuOpenedAt: self.anchor, reduceMotion: false, start: start)
        #expect(sourcesUpdated == pending)
        let confirmed = sourcesUpdated.observing(previous: balanceOnly, incoming: incoming,
            menuOpenedAt: self.anchor, reduceMotion: false, start: start)
        let transfer = try #require(confirmed.transfer)
        #expect(transfer.from == previous.frame)
        #expect(transfer.to == incoming.frame)

        let expiryPlusCharge = self.sample(700, amount: 250, sampledAt: sampledAt)
        #expect(pending.observing(previous: balanceOnly, incoming: expiryPlusCharge,
            menuOpenedAt: self.anchor, reduceMotion: false, start: start) == .idle)
        #expect(pending.observing(previous: balanceOnly, incoming: incoming,
            menuOpenedAt: self.anchor.addingTimeInterval(1), reduceMotion: false, start: start) == .idle)
    }

    @Test("A delayed charge can drain the last grain after the balance reaches zero")
    func debitToZero() throws {
        let previous = self.sample(100, amount: 50, sampledAt: self.anchor.addingTimeInterval(5))
        let date = self.anchor.addingTimeInterval(20)
        let balance = self.sample(0, amount: 50, sampledAt: date)
        let posted = self.sample(0, amount: 150, sampledAt: date)
        let waiting = WorkBuddyHourglassFlow.idle.observing(previous: previous, incoming: balance,
            menuOpenedAt: self.anchor, reduceMotion: false, start: date)
        let confirmed = waiting.observing(previous: balance, incoming: posted,
            menuOpenedAt: self.anchor, reduceMotion: false, start: date)
        let transfer = try #require(confirmed.transfer)
        #expect(transfer.from == previous.frame)
        #expect(transfer.to == WorkBuddyHourglassFrame(upper: 0, lower: 1))
    }

    private func sample(_ balance: Double, amount: Double?, sampledAt: Date, currentDay: Bool = true,
                        baselineAt: Date? = nil, coverage: WorkBuddyDailyCharge.Coverage? = nil,
                        chargeDate: Date? = nil) -> WorkBuddyHourglassSample {
        let reading = WorkBuddyCreditReading(balance: balance, baseline: 4_000, baselineAt: baselineAt ?? self.anchor,
                                             sampledAt: sampledAt, isCurrentDay: currentDay, timeZone: self.utc)
        let charge = WorkBuddyDailyCharge(date: chargeDate ?? self.anchor, amount: amount, coverage: coverage)
        return WorkBuddyHourglassSample(reading: reading, todayCharge: charge)
    }
}

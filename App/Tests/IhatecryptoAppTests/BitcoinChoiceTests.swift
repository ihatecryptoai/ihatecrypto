import ExecutionCore
import Foundation
@testable import TradeExecution
import Testing

/// Which coins a send spends, and which waiting sends «Speed up» may replace (the 2026-11-21 review).
@Suite struct BitcoinChoiceTests {
    /// One address's coins when they pay it: every address spent together would tie the deposit addresses on chain.
    @Test func coinsFromOneAddressWhenTheyAreEnough() {
        let coins: [(value: UInt64, address: UInt32)] = [(30_000, 0), (5_000, 1), (70_000, 2), (4_000, 2)]
        // 20 000 at 2 sat/vB fits address 0's coin alone (the smaller of the addresses that can pay it).
        #expect(BitcoinChoice.pick(coins, amount: 20_000, feeRate: 2) == [0])
        // 60 000 fits only address 2: its large coin.
        #expect(BitcoinChoice.pick(coins, amount: 60_000, feeRate: 2) == [2])
        // 90 000 needs more than one address: the largest coins first.
        #expect(BitcoinChoice.pick(coins, amount: 90_000, feeRate: 2) == [2, 0])
        // More than there is: all of them, and the signer says how short it is.
        #expect(BitcoinChoice.pick(coins, amount: 500_000, feeRate: 2) == [0, 1, 2, 3])
    }

    @Test func onlyASendWithChangeAndNoLaterChildIsSpedUp() {
        func w(_ id: String, rate: UInt64, spends: [String] = [], pays: [String]) -> Esplora.Waiting {
            var x = Esplora.Waiting(id: id, ours: true, value: 0, out: 10_000, fee: rate * 140, vsize: 140)
            x.spends = spends
            x.pays = pays
            return x
        }
        let first = "bc1qfirst", payee = "bc1qpayee"
        let a = w("a", rate: 2, pays: [payee, first])            // its change is spent by b
        let b = w("b", rate: 3, spends: ["a"], pays: [payee, first])
        let c = w("c", rate: 1, pays: [payee])                    // sends everything: no change
        let d = w("d", rate: 4, pays: [payee, first])
        #expect(Executor.bumpable([a, b, c, d], first: first).map(\.id) == ["b", "d"])
        #expect(Executor.bumpRate(b, market: nil) == 4 && Executor.bumpRate(b, market: 20) == 20 && Executor.bumpRate(d, market: 2) == 5)
    }
}

/// A bitcoin sale 1Click still waits for after its block is told again (it missed one told before the block, twice).
@Suite struct OneClickRetellTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let tx = String(repeating: "ab", count: 32)

    func sale(at: Date) -> Journal.Entry { .init(at: at, chain: "1click", id: "bc1qdeposit", kind: .signed, note: "0.000085 BTC → USDC, tx \(tx)") }

    @Test func aWaitingSaleIsToldAgainEveryFiveMinutes() {
        let entry = sale(at: t0)
        // Too soon after it was signed, or after it was last told: not yet.
        #expect(Executor.retell(entry, status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(120), last: nil) == nil)
        #expect(Executor.retell(entry, status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(400), last: nil) == tx)
        #expect(Executor.retell(entry, status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(500), last: t0.addingTimeInterval(400)) == nil)
        #expect(Executor.retell(entry, status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(800), last: t0.addingTimeInterval(400)) == tx)
        // Seen by 1Click, a receiving address, or an entry with no transaction: never.
        #expect(Executor.retell(entry, status: "PROCESSING", now: t0.addingTimeInterval(800), last: nil) == nil)
        #expect(Executor.retell(.init(at: t0, chain: "1click", id: "x", kind: .signed, note: "Receive: Sui USDC→Solana USDC 30"),
                                status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(800), last: nil) == nil)
        #expect(Executor.retell(.init(at: t0, chain: "1click", id: "x", kind: .signed, note: "12 USDC → BTC"),
                                status: "PENDING_DEPOSIT", now: t0.addingTimeInterval(800), last: nil) == nil)
    }
}

/// The coin choice under a name the test reads.
enum BitcoinChoice {
    static func pick(_ coins: [(value: UInt64, address: UInt32)], amount: UInt64, feeRate: UInt64) -> [Int] {
        Executor.chooseCoins(coins, amount: amount, feeRate: feeRate)
    }
}

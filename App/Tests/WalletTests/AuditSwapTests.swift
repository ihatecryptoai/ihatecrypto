import ExecutionCore
import Foundation
import IhatecryptoCore
import os
import Testing
@testable import TradeExecution
import WalletCore

// The 2026-11-18 money-loss audit, the EVM swap, bridge and deposit executors: what a trade that went through says
// when the node hasn't shown its credit, and what is checked before a wrap.

@Suite struct AuditSwapTests {
    /// A balance that hasn't grown is «not seen yet», never 0: asked again while it's stale, and a read that fails after
    /// the trade doesn't throw.
    @Test func aCreditNotSeenYetIsNeverZero() async {
        let reads = OSAllocatedUnfairLock(initialState: 0)
        // Stale twice, then the credit shows.
        let grown = await Executor.seen(above: UInt64(5), every: .zero) {
            let n = reads.withLock { n -> Int in n += 1; return n }
            if n == 2 { throw URLError(.timedOut) }
            return n < 3 ? 5 : 12
        }
        #expect(grown == 12 && reads.withLock { $0 } == 3)
        // Never shows, or lower (the same coin spent meanwhile): nil after the first read and `tries` more.
        reads.withLock { $0 = 0 }
        let stale = await Executor.seen(above: Decimal(5), tries: 3, every: .zero) { reads.withLock { $0 += 1 }; return 4 }
        #expect(stale == nil && reads.withLock { $0 } == 4)
        let failing: UInt64? = await Executor.seen(above: 5, tries: 2, every: .zero) { throw URLError(.notConnectedToInternet) }
        #expect(failing == nil)
    }

    /// A sale for USDC on Solana whose dollars the node hasn't shown says the sale went through, where the dollars are and
    /// the words that bring them: never «Sold … for 0 USDC» followed by a bridge of nothing.
    @Test func aSaleNotSeenYetSaysWhereItsDollarsAre() {
        let text = Executor.soldNotBridged(Decimal(string: "12.349")!, .base)
        #expect(text == "The sale went through, and its ≈ 12.34 USDC is on Base, not on Solana: the node there hasn't shown it yet, so nothing was bridged. "
            + "«move 12.34 USDC from base to solana» brings it once the balance shows it.")
    }

    /// The coin that goes into a wrap leaves the transactions after it their fees: checked before the wrap, with the most
    /// that can go in. With only the wrap's own fee checked, the approve and the supply ran out of gas.
    @Test func aWrapLeavesRoomForTheFeesAfterIt() {
        let eth = Decimal(string: "1000000000000000000")!
        // 400k gas and the quarter sendEVM adds, at 2 gwei: 0.001 ETH of fees.
        func room(have: Decimal, value: Decimal) -> Decimal? {
            Executor.roomForFees(have: UInt128(NSDecimalNumber(decimal: have).uint64Value), value: value, maxFee: 2_000_000_000, gas: Executor.supplyETHGas)
        }
        #expect(room(have: eth, value: eth * Decimal(string: "0.999")!) == nil)
        #expect(room(have: eth, value: eth * Decimal(string: "0.9995")!) == Decimal(string: "0.999")!)
        #expect(room(have: eth, value: eth) == Decimal(string: "0.999")!)
        // Less than the fees themselves: nothing can go in, and nothing underflows.
        #expect(room(have: eth / 10_000, value: 1) == 0)
    }

    /// Circle minted and the balance hasn't shown it within a minute: said so, never «0 USDC arrived».
    @Test func aCCTPMintNotSeenYetIsNotZeroArrived() {
        #expect(Executor.cctpArrived(Decimal(string: "499.93")!, on: "Arbitrum") == "499.93 USDC arrived.")
        let unseen = Executor.cctpArrived(nil, on: "Arbitrum")
        #expect(unseen == "Circle minted it on Arbitrum, and the balance there hasn't shown it yet. It's on its way in, not lost: don't send it again.")
    }

    /// «Stays as it is» and «before any money left» are said only when the journal shows nothing of the step went out.
    /// Gone out, the text says where the dollars are and drops the error's own «Nothing was signed».
    @Test func aStepThatStoppedIsWordedByWhatWentOut() {
        let error = ExecutionError("9.98 USDC on Base — below the half-dollar a bridge is worth. Nothing was signed.")
        #expect(Executor.sweepStopped("AERO", on: "Base", error, wentOut: false)
            == "AERO on Base stays as it is: 9.98 USDC on Base — below the half-dollar a bridge is worth. Nothing was signed.")
        #expect(Executor.sweepStopped("AERO", on: "Base", error, wentOut: true)
            == "AERO on Base: part of this went through before it stopped, so check the balances before selling it again. "
            + "9.98 USDC on Base — below the half-dollar a bridge is worth.")
        let step = "Step 1 of 2, Aave on Base → Jupiter Lend"
        #expect(Executor.withdrawStopped(step, from: "Aave on Base", error, wentOut: false, lies: "on Base")
            == step + " stopped before any money left Aave on Base: 9.98 USDC on Base — below the half-dollar a bridge is worth. Nothing was signed.")
        #expect(Executor.withdrawStopped(step, from: "Aave on Base", error, wentOut: true, lies: "on Base")
            == step + " stopped after the money left Aave on Base: the USDC is on Base, not in the next place. "
            + "9.98 USDC on Base — below the half-dollar a bridge is worth.")
    }

    /// Where a withdrawal's dollars are, by the bridge orders the journal holds since the step began: at home when no
    /// bridge was sent (one refused before signing isn't «on its way»), with the bridge while it's out, on Solana once it
    /// landed. An order from before the step, or one that failed, doesn't count as sent.
    @Test func aWithdrawalsDollarsAreNamedWhereTheBridgeLeftThem() {
        let start = Date(timeIntervalSince1970: 1_800_000_000.7), at = Date(timeIntervalSince1970: 1_800_000_000)   // the same whole second
        func entry(_ chain: String, _ id: String, _ kind: Journal.Entry.Kind, _ when: Date? = nil) -> Journal.Entry { .init(at: when ?? at, chain: chain, id: id, kind: kind) }
        func lies(_ entries: [Journal.Entry]) -> String { Executor.liesAfterWithdrawal(entries, since: start, home: "on Base") }
        // The withdrawal itself, in the same second, is no bridge.
        let withdrawal = [entry("base", "0xwithdraw", .signed), entry("base", "0xwithdraw", .confirmed), entry("hyperliquid", "17", .confirmed)]
        #expect(lies(withdrawal) == "on Base")
        #expect(lies(withdrawal + [entry("relay", "0xold", .signed, at.addingTimeInterval(-60))]) == "on Base")
        #expect(lies(withdrawal + [entry("relay", "0xa", .signed), entry("relay", "0xa", .failed)]) == "on Base")
        #expect(lies(withdrawal + [entry("relay", "0xa", .signed)]) == "with a bridge that was sent, on its way to Solana")
        #expect(lies(withdrawal + [entry("cctp", "3:0xb", .signed)]) == "with a bridge that was sent, on its way to Solana")
        #expect(lies(withdrawal + [entry("relay", "0xa", .signed), entry("relay", "0xa", .settled)]) == "on your Solana wallet")
        // What HLP's way back asks before it says «withdraw … to Solana» again: no Relay order sent since, or only failed ones.
        func relay(_ entries: [Journal.Entry]) -> [Journal.Entry.Kind] { Executor.bridgeOrders(entries, since: start, chains: ["relay"]) }
        #expect(relay(withdrawal).isEmpty && relay(withdrawal + [entry("cctp", "3:0xb", .signed)]).isEmpty)
        #expect(relay(withdrawal + [entry("relay", "0xa", .signed)]) == [.signed])
        #expect(relay(withdrawal + [entry("relay", "0xa", .signed), entry("relay", "0xa", .settled)]) == [.settled])
        #expect(relay(withdrawal + [entry("relay", "0xa", .signed), entry("relay", "0xa", .failed)]) == [.failed])
    }

    /// What a task bought goes on to the main wallet capped at what the wallet shows: the amount owed can be a quote, a hair
    /// over what filled. Nothing shown yet stays owed, and an unreadable balance leaves the send's own check to decide.
    @Test func whatATaskBoughtGoesOnCappedAtWhatIsThere() {
        let owed = Decimal(string: "100")!
        #expect(Executor.sendOn(owed: owed, held: Decimal(string: "250")!) == owed)
        #expect(Executor.sendOn(owed: owed, held: Decimal(string: "99.8")!) == Decimal(string: "99.8")!)   // filled 0.2 % under the quote
        #expect(Executor.sendOn(owed: owed, held: 0) == nil)
        #expect(Executor.sendOn(owed: owed, held: nil) == owed)
    }

    /// The journal's word on whether money moved since a step began: a confirmed sale or a send with no outcome yet does,
    /// an approve alone or anything from before doesn't.
    @Test func theJournalSaysWhetherMoneyWentOutSinceAStepBegan() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = Journal(url: url)
        let e = Executor(wallet: TradeWallet(solana: "", evm: "0x0"), signer: ZeroSigner(), journal: journal) { _ in }
        let earlier = Date(timeIntervalSinceNow: -600), start = Date()
        try journal.append(.init(at: earlier, chain: "base", id: "0xold", kind: .signed, note: "Sell 5 AERO"))
        try journal.append(.init(at: earlier, chain: "base", id: "0xold", kind: .confirmed))
        #expect(await e.wentOut(since: start) == false)
        // An approve that went through moves no money.
        try journal.append(.init(chain: "base", id: "0xapprove", kind: .signed, note: "Approve exactly 5 AERO to Uniswap"))
        try journal.append(.init(chain: "base", id: "0xapprove", kind: .confirmed))
        #expect(await e.wentOut(since: start) == false)
        // The sale did.
        try journal.append(.init(chain: "base", id: "0xsale", kind: .signed, note: "Sell 5 AERO"))
        try journal.append(.init(chain: "base", id: "0xsale", kind: .confirmed))
        #expect(await e.wentOut(since: start))
        // So does a send whose outcome isn't known.
        let other = Journal(url: FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl"))
        defer { try? FileManager.default.removeItem(at: other.url) }
        let waiting = Executor(wallet: TradeWallet(solana: "", evm: "0x0"), signer: ZeroSigner(), journal: other) { _ in }
        try other.append(.init(chain: "relay", id: "0xorder", kind: .signed, note: "Base USDC→Solana 5"))
        #expect(await waiting.wentOut(since: start))
    }

    /// Kamino's first-deposit rent is never free for want of a price: with no SOL price Kamino isn't offered as a new
    /// place, and with a position already open there is no rent to price.
    @Test func kaminosRentIsNotFreeWithoutAPrice() {
        let rent = Decimal(string: "0.03")!
        #expect(Executor.kaminoEntryCost(rent: rent, solPrice: 150) == Decimal(string: "4.5")!)
        #expect(Executor.kaminoEntryCost(rent: rent, solPrice: nil) == nil)
        #expect(Executor.kaminoEntryCost(rent: rent, solPrice: 0) == nil)
        #expect(Executor.kaminoEntryCost(rent: 0, solPrice: nil) == 0)
    }
}

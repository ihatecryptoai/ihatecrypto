import Foundation
@testable import IhatecryptoApp
import Testing

/// refresh() waits for each network's read at most `Workspace.readLimit`: one hanging read used to hold every number
/// on screen for minutes (2026-10-28).
@Suite struct RefreshLimitTests {
    @Test func aHangingReadIsLeftAfterItsLimitAndStillFinishes() async throws {
        final class Box { var finished = false }
        let box = Box(), start = ContinuousClock.now
        await Workspace.limited(.milliseconds(100)) {
            try? await Task.sleep(for: .seconds(3))
            box.finished = true
        }
        // Generous: the main actor is shared with every other test running at once.
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(!box.finished)
        // Not cancelled: it lands late (and land() decides whether it's still the newest).
        for _ in 0..<60 where !box.finished { try await Task.sleep(for: .milliseconds(100)) }
        #expect(box.finished)
    }

    @Test func aQuickReadReturnsAtOnce() async {
        let start = ContinuousClock.now
        await Workspace.limited(.seconds(5)) { }
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    /// Two reads of one network overlapping: the later one landed first, so the earlier one, read before the move, never
    /// lands over it; another network's read is its own.
    @Test func anOlderReadNeverLandsOverANewerOne() {
        let reads = NetworkReads()
        let before = reads.begin("hyperliquid"), after = reads.begin("hyperliquid"), solana = reads.begin("solana")
        #expect(reads.accept("hyperliquid", after))
        #expect(!reads.accept("hyperliquid", before))
        #expect(reads.accept("solana", solana))
        // In order, each lands.
        let next = reads.begin("hyperliquid")
        #expect(reads.accept("hyperliquid", next))
    }

    /// Every network refresh() reads, on its own: a read that began before the move and lands after the read that began
    /// after it is dropped (the repaid loan that came back, 2026-10-28), and the networks don't block each other.
    @Test func everyNetworkKeepsItsOwnOrder() {
        let reads = NetworkReads()
        let networks = ["markets", "solana", "hyperliquid", "base", "robinhood", "tokens", "automation", "bitcoin"]
        for net in networks {
            let beforeMove = reads.begin(net), afterMove = reads.begin(net)
            #expect(reads.accept(net, afterMove), "\(net)")
            #expect(!reads.accept(net, beforeMove), "\(net): an older read landed over a newer one")
        }
        // A read that may land but doesn't apply (another wallet since) leaves the order where it was.
        let a = reads.begin("solana"), b = reads.begin("solana")
        #expect(reads.may("solana", a))   // not landed: b hasn't landed yet
        #expect(reads.accept("solana", b))
        #expect(!reads.may("solana", a))
    }
}

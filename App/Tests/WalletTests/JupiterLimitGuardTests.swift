import Foundation
@testable import SolanaChain
import Testing
@testable import TxGuard
import WalletCore

/// An order Jupiter's Trigger v1 built on 2026-12-04 for the public test wallet («abandon … about»): 10 USDC for at
/// least 0.1 SOL, until 2027-01-15 (expiredAt 1800000000), Jupiter's own compute budget and the wSOL account it opens.
private let jupiterLimitWire =
    "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAQAJDvA2J2JGp1ud4zSe1C" +
    "sV4jL2UY/CD1/NTx1k6B+b0lj3p//dAQZ6YpPykfEMDY4P2ukjQRtQHokblgDaaXFPjXB4I6+eP7fMO5dO9s9JVEQlI1US6IXpyRMbYWSGOG+b" +
    "DOyy2QNPzCiVCx45MhqhZdGQei8Fwpj4gSXu7MmHmFJIQNLyfEYfKen+uhq4rNOUlqnGWwrmKnE/AflBqZO/Ve0DBkZv5SEXMv/srbpyw5vnvI" +
    "zlu8X3EmssQ5s6QAAAAIyXJY9OJInxuz0QKRSODYMLWhOZ2v8QhASOe9jb6fhZBpuIV/6rgYT7aH9jRhjANdrEOdwa6ztVmKDwAAAAAAEAAAAA" +
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAbd9uHXZaGT2cvhRs7reawctIXtX1s3kTqM9YV+/wCpCsNKlsFmcVpgwSM+yiWKDfMLHshY4H" +
    "Rcc2oSYmZjSyIQiYnNzGGPBnZ0rGd+KZqtsSj+INnM2CjlCMnxv5sw68b6evO+2606PWXzaqvJdDGxu+TC0vbg5HymAgNFL11hkn9sh+xDEAWX" +
    "2S7IDh4PwuUsi7/8dQ+DB2YEV+4zsuGH0nExUHAJ4rCcjtMweMXwH9dT4ymxSAYSltZPSHikNwQFAAkDoIYBAAAAAAAFAAUCoIYBAAYGAAEABw" +
    "gJAQEKDwAAAgMECwoMBwkJCAYNCjaFbkqvcJ/1nxkKyYgmM6RHgJaYAAAAAAAA4fUFAAAAAAEA0klrAAAAAAABAAABAAAAAAAAAAAA"

private let maker = "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"

@Test func guardReadsAJupiterLimitOrderOfOurOwn() throws {
    let wire = try #require(Data(base64Encoded: jupiterLimitWire))
    let m = try SolanaMessage.parse(transaction: wire)
    let v = SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: maker), tokenOwners: [:])
    #expect(v.ok, "\(v.problems)")
    #expect(v.swaps)
    #expect(v.checks.contains { $0.contains("10 USDC → the order, for at least 0.1 SOL until 2027-01-15") }, "\(v.checks)")
    // The order account is the maker's own: ["order", maker, id].
    #expect(SolanaGuard.jupiterLimitOrder(maker: maker, id: 0x47a4_3326_88c9_0a19) == "95yV7FoyzpwNPW78xEdFbgkjZCiAGAJfbook1QxLBBST")
    // Another wallet's order isn't ours to open.
    #expect(!SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: "5P2eQoLncuFMjAmNNF4PspnAXYNaDSE2t1gb5os76Svw"), tokenOwners: [:]).ok)
}

@Test func guardRefusesAJupiterLimitOrderWithSlippageOrAFee() throws {
    let wire = try #require(Data(base64Encoded: jupiterLimitWire))
    let m = try SolanaMessage.parse(transaction: wire)
    let ix = try #require(m.instructions.last)
    #expect(SolanaGuard.jupiterLimitArgs(ix.data)?.making == 10_000_000)
    #expect(SolanaGuard.jupiterLimitArgs(ix.data)?.taking == 100_000_000)
    #expect(SolanaGuard.jupiterLimitArgs(ix.data)?.expires == 1_800_000_000)
    // The same order with 1% of slippage, or a 1% fee to a referrer: it could fill for less than it names.
    var slipped = ix.data
    let at = slipped.startIndex + 32 + 9 + 1   // after expired_at Some(i64) and fee_bps None: slippage_bps
    #expect(slipped[at] == 1)
    slipped[at + 1] = 100
    #expect(SolanaGuard.jupiterLimitArgs(slipped)?.slippageBps == 100)
    var fee = ix.data
    fee.replaceSubrange((fee.startIndex + 41)..<(fee.startIndex + 42), with: Data([1, 100, 0]))
    #expect(SolanaGuard.jupiterLimitArgs(fee)?.feeBps == 100)
    for data in [slipped, fee] {
        let start = try #require(wire.range(of: ix.data))
        var tampered = wire
        tampered.replaceSubrange(start, with: data)
        // The instruction's data length is one byte before it: grown by the fee's two bytes.
        if data.count != ix.data.count { tampered[start.lowerBound - 1] = UInt8(data.count) }
        let t = try SolanaMessage.parse(transaction: tampered)
        let v = SolanaGuard.check(t, accounts: t.staticKeys, policy: SolanaPolicy(owner: maker), tokenOwners: [:])
        #expect(v.problems.contains { $0.contains("slippage") }, "\(v.problems)")
    }
}

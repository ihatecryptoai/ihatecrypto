import Foundation
import P256K
import Testing
@testable import WalletCore

/// The account key (BIP-84's zpub for the public phrase) derives the receive addresses without the seed: a new one for
/// every deposit, the same ones every BIP-84 wallet shows.
@Suite struct BitcoinAccountTests {
    let seed = try! Mnemonic.seed("abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about", passphrase: "")

    func account() throws -> BitcoinXpub {
        let a = try Derivation.secp256k1Extended(seed: seed, path: WalletPath.bitcoinAccount)
        return try BitcoinXpub(privateKey: a.key, chain: a.chain)
    }

    @Test func theAccountKeyIsBIP84sZpub() throws {
        // zpub6rFR7y4Q2AijBEqTUquhVz398htDFrtymD9xYYfG1m4wAcvPhXNfE3EfH1r1ADqtfSdVCToUG868RvUUkgDKf31mGDtKsAYz2oz2AGutZYs
        let payload = try #require(AddressCheck.base58Check("zpub6rFR7y4Q2AijBEqTUquhVz398htDFrtymD9xYYfG1m4wAcvPhXNfE3EfH1r1ADqtfSdVCToUG868RvUUkgDKf31mGDtKsAYz2oz2AGutZYs"))
        #expect(payload.count == 78)
        let xpub = try account()
        #expect(xpub.chain == payload.subdata(in: payload.startIndex + 13 ..< payload.startIndex + 45))
        #expect(xpub.key == payload.subdata(in: payload.startIndex + 45 ..< payload.startIndex + 78))
        #expect(BitcoinXpub(hex: xpub.hex) == xpub)
    }

    @Test func receiveAddressesFromThePublicKeyMatchThePrivateOnes() throws {
        let xpub = try account()
        #expect(try xpub.receive(0..<2) == ["bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu", "bc1qnjg0jd8228aq7egyzacy8cys3knf9xvrerkf9g"])
        #expect(BitcoinAccount.address(publicKey: try xpub.child(1).child(0).key) == "bc1q8c6fshw2dlwun7ekn9qwf37cu2rn755upcp6el")   // change, BIP-84
        for i: UInt32 in [5, 99, 1_234] {
            let key = try Derivation.secp256k1(seed: seed, path: WalletPath.bitcoinReceive(i))
            #expect(try xpub.receive(i..<i + 1) == [try BitcoinAccount.address(privateKey: key)])
        }
        #expect(throws: WalletError.self) { try xpub.child(0x8000_0000) }
    }

    /// Two coins at two addresses: each input signed by its own key, and a replacement's check reads each one back.
    func spend() throws -> (tx: BitcoinTransaction, coins: [(previous: Data, index: UInt32, value: UInt64)], owners: [Data], keys: [Data], change: Data, pays: Data) {
        let keys = try [0, 3].map { try Derivation.secp256k1(seed: seed, path: WalletPath.bitcoinReceive(UInt32($0))) }
        let owners = try keys.map { BitcoinAccount.p2wpkh(try BitcoinAccount.pubKeyHash(privateKey: $0)) }
        let coins: [(previous: Data, index: UInt32, value: UInt64)] = [(Data(repeating: 1, count: 32), 0, 30_000), (Data(repeating: 2, count: 32), 1, 20_000)]
        let pays = try #require(BitcoinAccount.script(paying: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4"))
        let plan = try BitcoinSpend.plan(coins: coins, to: pays, amount: 25_000, change: owners[0], feeRate: 2)
        var tx = plan.transaction
        try tx.signP2WPKH(keys: keys, values: plan.values)
        return (tx, coins, owners, keys, owners[0], pays)
    }

    @Test func eachInputCarriesItsOwnKeysSignature() throws {
        let s = try spend()
        let pubs = try s.keys.map { try P256K.Signing.PrivateKey(dataRepresentation: $0).publicKey.dataRepresentation }
        #expect(s.tx.signedP2WPKH(0, by: pubs[0], value: 30_000) && s.tx.signedP2WPKH(1, by: pubs[1], value: 20_000))
        #expect(!s.tx.signedP2WPKH(0, by: pubs[1], value: 30_000))   // another key
        #expect(!s.tx.signedP2WPKH(0, by: pubs[0], value: 30_001))   // another value: another digest
        var changed = s.tx
        changed.outputs[0].value -= 1
        #expect(!changed.signedP2WPKH(0, by: pubs[0], value: 30_000))   // the signature covers the outputs
    }

    @Test func aReplacementKeepsTheRecipientsAndPaysMoreFromTheChange() throws {
        let s = try spend()
        let oldFee = 50_000 - s.tx.outputs.reduce(UInt64(0)) { $0 + $1.value }
        let bump = try BitcoinSpend.bump(s.tx, spent: s.coins, owners: s.owners, change: s.change, feeRate: 10)
        #expect(bump.oldFee == oldFee && bump.fee > oldFee)
        #expect(bump.transaction.outputs.filter { $0.script != s.change } == s.tx.outputs.filter { $0.script != s.change })
        #expect(bump.transaction.inputs.map(\.previous) == s.tx.inputs.map(\.previous) && bump.transaction.inputs.allSatisfy { $0.sequence == 0xffff_fffd })
        let change = try #require(bump.transaction.outputs.first { $0.script == s.change }).value
        #expect(change == s.tx.outputs.first { $0.script == s.change }!.value - (bump.fee - oldFee))
        // BIP-125: the new fee pays for its own size at 1 sat/vB on top of the old one.
        var sized = bump.transaction
        for i in sized.inputs.indices { sized.inputs[i].witness = [Data(count: 73), Data(count: 33)] }
        #expect(bump.fee >= oldFee + UInt64(sized.vsize) && bump.fee >= 10 * UInt64(sized.vsize))
    }

    @Test func onlyItsOwnSignedSendIsReplaced() throws {
        let s = try spend()
        // Not more than the send's own rate, nor past the cap.
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(s.tx, spent: s.coins, owners: s.owners, change: s.change, feeRate: 2) }
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(s.tx, spent: s.coins, owners: s.owners, change: s.change, feeRate: 900) }
        // Unsigned, or signed by someone else: refused.
        var unsigned = s.tx
        for i in unsigned.inputs.indices { unsigned.inputs[i].witness = [] }
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(unsigned, spent: s.coins, owners: s.owners, change: s.change, feeRate: 10) }
        var foreign = s.tx
        let stranger = Data(repeating: 7, count: 32)
        try foreign.signP2WPKH(keys: [stranger, stranger], values: s.coins.map(\.value))
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(foreign, spent: s.coins, owners: s.owners, change: s.change, feeRate: 10) }
        // Other coins than the send's: refused.
        var other = s.coins
        other[1].value = 20_001
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(s.tx, spent: other, owners: s.owners, change: s.change, feeRate: 10) }
        // No change to pay from: refused. A change that would be dust goes to the fee whole.
        #expect(throws: WalletError.self) { try BitcoinSpend.bump(s.tx, spent: s.coins, owners: s.owners, change: Data([0x00, 0x14]) + Data(count: 20), feeRate: 10) }
        let big = try BitcoinSpend.bump(s.tx, spent: s.coins, owners: s.owners, change: s.change, feeRate: 120)
        #expect(!big.transaction.outputs.contains { $0.script == s.change } && big.fee == 25_000)
    }
}

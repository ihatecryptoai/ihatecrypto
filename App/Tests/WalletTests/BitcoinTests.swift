import Foundation
import P256K
import Testing
@testable import WalletCore

/// The RIPEMD-160 paper's vectors (checked against OpenSSL, 2026-11-21), the 64-byte block edge and a million «a».
@Test func ripemd160MatchesThePaper() {
    let cases = ["": "9c1185a5c5e9fc54612808977ee8f548b2258d31", "abc": "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc",
                 "message digest": "5d0689ef49d2fae572b881b123a85ffa21595f36",
                 String(repeating: "1234567890", count: 8): "9b752e45573d4b39f4dbd3323cab82bf63326bfb"]
    for (m, h) in cases { #expect(RIPEMD160.hash(Data(m.utf8)).hex == h, "\(m)") }
    #expect(RIPEMD160.hash(Data(repeating: 0x61, count: 1_000_000)).hex == "52783243c1697bdbe16d37f97f68f08325dc1528")
}

/// BIP-84's test vectors: the same phrase gives the same bc1q… addresses as every BIP-84 wallet.
@Test func bip84AddressesFromThePublicPhrase() throws {
    let seed = try Mnemonic.seed("abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about", passphrase: "")
    #expect(WalletPath.bitcoin(0) == "m/84'/0'/0'/0/0")
    let key = try Derivation.secp256k1(seed: seed, path: WalletPath.bitcoin(0))
    #expect(try P256K.Signing.PrivateKey(dataRepresentation: key).publicKey.dataRepresentation.hex == "0330d54fd0dd420a6e5f8d3624f5f3482cae350f79d5f0753bf5beef9c2d91af3c")
    #expect(try BitcoinAccount.address(privateKey: key) == "bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu")
    #expect(try BitcoinAccount.address(privateKey: Derivation.secp256k1(seed: seed, path: "m/84'/0'/0'/0/1")) == "bc1qnjg0jd8228aq7egyzacy8cys3knf9xvrerkf9g")
    #expect(try BitcoinAccount.address(privateKey: Derivation.secp256k1(seed: seed, path: "m/84'/0'/0'/1/0")) == "bc1q8c6fshw2dlwun7ekn9qwf37cu2rn755upcp6el")
}

/// The encoder's addresses read back through AddressCheck's own decoder, and every address kind pays the script it names.
@Test func bitcoinScriptsForEveryAddressKind() {
    let program = Data(hex: "751e76e8199196d454941c45d1b3a323f1433bd6")!
    let a = BitcoinAccount.segwit(program: program)
    #expect(a == "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")   // BIP-173's own example
    #expect(AddressCheck.segwit(a, hrp: "bc")?.program == program)
    #expect(AddressCheck.problem(a, network: .bitcoin) == nil)
    #expect(BitcoinAccount.script(paying: a)?.hex == "0014751e76e8199196d454941c45d1b3a323f1433bd6")
    #expect(BitcoinAccount.script(paying: "bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0")?.hex
            == "512079be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798")   // BIP-350
    #expect(BitcoinAccount.script(paying: "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa")?.hex == "76a91462e907b15cbf27d5425399ebf6f0fb50ebb88f1888ac")
    #expect(BitcoinAccount.script(paying: "3J98t1WpEZ73CNmQviecrnyiWrnqRhWNLy")?.hex == "a914b472a266d0bd89c13706a4132ccfb16f7c3b9fcb87")
    // A changed character, a testnet address, an EVM one: no script, so nothing is ever paid to them.
    #expect(BitcoinAccount.script(paying: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5") == nil)
    #expect(BitcoinAccount.script(paying: "tb1qw508d6qejxtdg4y5r3zarvary0c5xw7kxpjzsx") == nil)
    #expect(BitcoinAccount.script(paying: "0x0000000000000000000000000000000000000001") == nil)
    #expect(BitcoinAccount.btc(12_345) == "0.00012345")
    #expect(BitcoinAccount.btc(100_000_000) == "1")
}

/// BIP-143's native P2WPKH example: the same digest and the same signature (RFC 6979, low S), and the signed transaction
/// read and written back byte for byte.
@Test func bip143NativeP2WPKHSignsLikeTheSpec() throws {
    let unsigned = Data(hex: "0100000002fff7f7881a8099afa6940d42d1e7f6362bec38171ea3edf433541db4e4ad969f0000000000eeffffffef51e1b804cc89d182d279655c3aa89e815b1b309fe287d9b2b55d57b90ec68a0100000000ffffffff02202cb206000000001976a9148280b37df378db99f66f85c95a783a76ac7a6d5988ac9093510d000000001976a9143bde42dbee7e4dbe6a21b2d50ce2f0167faa815988ac11000000")!
    let tx = try BitcoinTransaction.parse(unsigned)
    #expect(tx.serialized() == unsigned)
    let digest = tx.sighash(1, pubKeyHash: Data(hex: "1d0f172a0ecb48aee1be1f2687d2963ae33f71a1")!, value: 600_000_000)
    #expect(digest.hex == "c37af31116d1b27caf68aae9e3ac82f1477929014d5b917657d0eb49478cb670")
    let key = P256K.Signing.PrivateKey.self
    let signature = try key.init(dataRepresentation: Data(hex: "619c335025c7f4012e556c2a58b2506e30b8511b53ade95ea316fd8c3286feb9")!)
        .signature(for: HashDigest(Array(digest))).derRepresentation
    #expect(signature.hex + "01" == "304402203609e17b84f6a7d30c80bfa610b5b4542f32a8a0d5447a12fb1366d7f01cc44a0220573a954c4518331561406f90300e8f3358f51928d43c212a8caed02de67eebee01")
    let signed = Data(hex: "01000000000102fff7f7881a8099afa6940d42d1e7f6362bec38171ea3edf433541db4e4ad969f00000000494830450221008b9d1dc26ba6a9cb62127b02742fa9d754cd3bebf337f7a55d114c8e5cdd30be022040529b194ba3f9281a99f2b1c0a19c0489bc22ede944ccf4ecbab4cc618ef3ed01eeffffffef51e1b804cc89d182d279655c3aa89e815b1b309fe287d9b2b55d57b90ec68a0100000000ffffffff02202cb206000000001976a9148280b37df378db99f66f85c95a783a76ac7a6d5988ac9093510d000000001976a9143bde42dbee7e4dbe6a21b2d50ce2f0167faa815988ac000247304402203609e17b84f6a7d30c80bfa610b5b4542f32a8a0d5447a12fb1366d7f01cc44a0220573a954c4518331561406f90300e8f3358f51928d43c212a8caed02de67eebee0121025476c2e83188368da1ff3e292e7acafcdb3566bb0ad253f62fc70f07aeee635711000000")!
    let read = try BitcoinTransaction.parse(signed)
    #expect(read.serialized() == signed)
    #expect(read.outputs == tx.outputs && read.lockTime == 0x11)
    // Witnesses aren't part of the id: dropping them leaves it as it was.
    var bare = read
    bare.inputs[1].witness = []
    #expect(bare.hash == read.hash)
    #expect(read.inputs[1].witness.map(\.hex) == [signature.hex + "01", "025476c2e83188368da1ff3e292e7acafcdb3566bb0ad253f62fc70f07aeee6357"])
    #expect(throws: (any Error).self) { try BitcoinTransaction.parse(signed + Data([0])) }
    #expect(throws: (any Error).self) { try BitcoinTransaction.parse(signed.dropLast()) }
}

/// The spend the signer makes: the amount out, change back to our own script, the fee on the size it signs, dust to the
/// fee, «all» less the fee, and the refusals.
@Test func bitcoinSpendPlansAndSigns() throws {
    let key = Data(hex: "619c335025c7f4012e556c2a58b2506e30b8511b53ade95ea316fd8c3286feb9")!
    let own = BitcoinAccount.p2wpkh(try BitcoinAccount.pubKeyHash(privateKey: key))
    let to = BitcoinAccount.script(paying: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")!
    let coins = [(previous: Data(repeating: 1, count: 32), index: UInt32(0), value: UInt64(50_000)),
                 (previous: Data(repeating: 2, count: 32), index: UInt32(3), value: UInt64(30_000))]
    let p = try BitcoinSpend.plan(coins: coins, to: to, amount: 20_000, change: own, feeRate: 2)
    #expect(p.sent == 20_000 && p.sent + p.fee + p.change == 80_000)
    #expect(p.transaction.outputs.map(\.script) == [to, own])
    var tx = p.transaction
    try tx.signP2WPKH(privateKey: key, values: p.values)
    #expect(UInt64(tx.vsize) * 2 <= p.fee)   // never short of the rate asked
    #expect(p.fee - UInt64(tx.vsize) * 2 <= 4)   // and over by a byte or two of signature at most
    #expect(tx.inputs.allSatisfy { $0.witness.count == 2 && $0.sequence == 0xffff_fffd })
    #expect(try BitcoinTransaction.parse(tx.serialized()) == tx)
    // Each signature verifies against its own digest, the coin's value inside it.
    let pub = try P256K.Signing.PrivateKey(dataRepresentation: key).publicKey
    for i in tx.inputs.indices {
        let der = tx.inputs[i].witness[0].dropLast()
        let digest = tx.sighash(i, pubKeyHash: BitcoinAccount.hash160(pub.dataRepresentation), value: p.values[i])
        let signature = try P256K.Signing.ECDSASignature(derRepresentation: der), hashed = try HashDigest(Array(digest))
        #expect(pub.isValidSignature(signature, for: hashed))
    }
    // All of it: one output, the fee taken off.
    let all = try BitcoinSpend.plan(coins: coins, to: to, amount: nil, change: own, feeRate: 3)
    #expect(all.transaction.outputs.count == 1 && all.sent + all.fee == 80_000 && all.change == 0)
    // A rest under dust goes to the fee, never as an output nodes won't relay.
    let close = try BitcoinSpend.plan(coins: coins, to: to, amount: 79_400, change: own, feeRate: 1)
    #expect(close.transaction.outputs.count == 1 && close.fee == 600)
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: coins, to: to, amount: 80_000, change: own, feeRate: 1) }
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: coins, to: to, amount: 500, change: own, feeRate: 1) }
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: coins, to: to, amount: 1_000, change: own, feeRate: 501) }
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: [], to: to, amount: 1_000, change: own, feeRate: 1) }
}

/// The signer's count of the coins: from the transaction that made each, never from a value the app names.
@Test func bitcoinCoinsAreReadFromTheirOwnTransactions() throws {
    let key = Data(hex: "619c335025c7f4012e556c2a58b2506e30b8511b53ade95ea316fd8c3286feb9")!
    let own = BitcoinAccount.p2wpkh(try BitcoinAccount.pubKeyHash(privateKey: key))
    let other = BitcoinAccount.script(paying: "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")!
    var made = BitcoinTransaction(inputs: [.init(previous: Data(repeating: 7, count: 32), index: 0)],
                                  outputs: [.init(value: 40_000, script: other), .init(value: 25_000, script: own)])
    made.inputs[0].witness = [Data(count: 71), Data(count: 33)]
    let raw = made.serialized()
    let coins = try BitcoinSpend.read([(raw, 1)], paying: own)
    #expect(coins.count == 1 && coins[0].value == 25_000 && coins[0].index == 1 && coins[0].previous == made.hash)
    #expect(throws: (any Error).self) { try BitcoinSpend.read([(raw, 0)], paying: own) }          // someone else's output
    #expect(throws: (any Error).self) { try BitcoinSpend.read([(raw, 2)], paying: own) }          // no such output
    #expect(throws: (any Error).self) { try BitcoinSpend.read([(raw, 1), (raw, 1)], paying: own) } // the same coin twice
    #expect(throws: (any Error).self) { try BitcoinSpend.read([(raw.dropLast(), 1)], paying: own) }
}

/// What the signer won't pay or count: an output kind anyone can spend, and sums past all the bitcoin there is.
@Test func bitcoinRefusesUnspendableScriptsAndImpossibleSums() throws {
    // BIP-350's examples of a version 16 and a 2-byte version 2 program: valid addresses, outputs anyone can spend.
    for a in ["bc1sw50qgdz25j", "bc1zw508d6qejxtdg4y5r3zarvaryvaxxpcs",
              "bc1pw508d6qejxtdg4y5r3zarvary0c5xw7kw508d6qejxtdg4y5r3zarvary0c5xw7kt5nd6y"] {   // and taproot's version with 40 bytes
        #expect(AddressCheck.segwit(a, hrp: "bc") != nil, "\(a)")   // the address itself is valid
        #expect(BitcoinAccount.script(paying: a) == nil, "\(a)")
    }
    let own = BitcoinAccount.p2wpkh(Data(repeating: 1, count: 20)), to = BitcoinAccount.p2wpkh(Data(repeating: 2, count: 20))
    let huge = [(previous: Data(repeating: 1, count: 32), index: UInt32(0), value: UInt64.max)]
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: huge, to: to, amount: 1_000, change: own, feeRate: 1) }
    let one = [(previous: Data(repeating: 1, count: 32), index: UInt32(0), value: UInt64(10_000))]
    #expect(throws: (any Error).self) { try BitcoinSpend.plan(coins: one, to: to, amount: UInt64.max, change: own, feeRate: 1) }
}

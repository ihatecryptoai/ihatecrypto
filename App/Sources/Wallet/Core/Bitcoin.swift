import CryptoKit
import Foundation
import P256K

/// Native Bitcoin from the wallet's phrase: the BIP-84 address m/84'/0'/0'/0/0 (bc1q…), the one Sparrow, Electrum,
/// BlueWallet and a Ledger show first for the same phrase, and the transactions the signer builds and signs for it.
// ponytail: one address, change back to it — any BIP-84 wallet finds the coins. A fresh address per receive needs gap-limit
// scanning on every balance read; add it when privacy matters more than one address to compare by eye.
public enum BitcoinAccount {
    /// The wallet's bc1q… address: the compressed public key's HASH160 as a version 0 witness program.
    public static func address(privateKey: Data) throws -> String {
        segwit(program: try pubKeyHash(privateKey: privateKey))
    }

    /// The bc1q… address of a compressed public key.
    public static func address(publicKey: Data) -> String { segwit(program: hash160(publicKey)) }

    public static func pubKeyHash(privateKey: Data) throws -> Data {
        hash160(try P256K.Signing.PrivateKey(dataRepresentation: privateKey).publicKey.dataRepresentation)
    }

    /// RIPEMD-160 of SHA-256: how Bitcoin names a key in an address.
    public static func hash160(_ data: Data) -> Data { RIPEMD160.hash(Data(SHA256.hash(data: data))) }

    /// The output script of a P2WPKH address: OP_0 and the 20-byte key hash.
    public static func p2wpkh(_ pubKeyHash: Data) -> Data { Data([0x00, 0x14]) + pubKeyHash }

    /// A bc1… address for a witness program: bech32 for version 0 (BIP-173), bech32m after (BIP-350).
    public static func segwit(version: Int = 0, program: Data) -> String {
        var values = [version], acc = 0, bits = 0
        for byte in program {
            acc = (acc << 8 | Int(byte)) & 0xfff
            bits += 8
            while bits >= 5 { bits -= 5; values.append((acc >> bits) & 31) }
        }
        if bits > 0 { values.append((acc << (5 - bits)) & 31) }
        let hrp = "bc", mod = Bech32.polymod(Bech32.expand(hrp) + values + [0, 0, 0, 0, 0, 0]) ^ (version == 0 ? 1 : Bech32.m)
        let checksum = (0..<6).map { (mod >> (5 * (5 - $0))) & 31 }
        return hrp + "1" + String((values + checksum).map { Bech32.charset[$0] })
    }

    /// The output script that pays `address` on Bitcoin's main network — P2PKH (1…), P2SH (3…) or a witness program
    /// (bc1q…, bc1p…) — its checksum checked. nil when it isn't one.
    public static func script(paying address: String) -> Data? {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.lowercased().hasPrefix("bc1") {
            // Version 0 (20 or 32 bytes, checked by the reader) and taproot's 32 bytes: later versions and other lengths
            // are outputs anyone can spend today.
            guard let (version, program) = AddressCheck.segwit(a, hrp: "bc"), version == 0 || (version == 1 && program.count == 32) else { return nil }
            return Data([version == 0 ? 0 : UInt8(0x50 + version), UInt8(program.count)]) + program
        }
        guard let p = AddressCheck.base58Check(a), p.count == 21 else { return nil }
        switch p[0] {
        case 0x00: return Data([0x76, 0xa9, 0x14]) + p.dropFirst() + Data([0x88, 0xac])
        case 0x05: return Data([0xa9, 0x14]) + p.dropFirst() + Data([0x87])
        default: return nil
        }
    }

    /// Satoshis as BTC, every digit kept: «0.00012345».
    public static func btc(_ sats: UInt64) -> String {
        let whole = sats / 100_000_000, frac = sats % 100_000_000
        guard frac > 0 else { return "\(whole)" }
        var f = String(frac)
        f = String(repeating: "0", count: 8 - f.count) + f
        while f.hasSuffix("0") { f.removeLast() }
        return "\(whole).\(f)"
    }

    /// Public Esplora servers that answer without a key (checked 2026-11-21): balances, coins, fees, broadcast. The second
    /// is asked when the first fails. Every read tells the server the address and this Mac's IP.
    public static let esplora = ["https://mempool.space/api", "https://blockstream.info/api"]
}

/// Bech32's checksum, shared by the encoder above and AddressCheck.segwit's reader.
enum Bech32 {
    static let charset = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l")
    /// What a bech32m checksum leaves (BIP-350); bech32's leaves 1.
    static let m = 0x2bc830a3

    static func expand(_ hrp: String) -> [Int] {
        hrp.unicodeScalars.map { Int($0.value) >> 5 } + [0] + hrp.unicodeScalars.map { Int($0.value) & 31 }
    }

    static func polymod(_ values: [Int]) -> Int {
        let generator = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
        var check = 1
        for v in values {
            let top = check >> 25
            check = (check & 0x1ffffff) << 5 ^ v
            for i in 0..<5 where (top >> i) & 1 == 1 { check ^= generator[i] }
        }
        return check
    }
}

/// A Bitcoin transaction: what the signer builds from coins it checked itself, and reads back from raw bytes.
public struct BitcoinTransaction: Equatable, Sendable {
    public struct Input: Equatable, Sendable {
        /// The spent transaction's id in its internal byte order (explorers show it reversed).
        public var previous: Data
        public var index: UInt32
        public var script = Data()
        /// 0xfffffffd: replaceable (BIP-125), so a stuck one can be sent again with a higher fee.
        public var sequence: UInt32 = 0xffff_fffd
        public var witness: [Data] = []

        public init(previous: Data, index: UInt32, script: Data = Data(), sequence: UInt32 = 0xffff_fffd) {
            (self.previous, self.index, self.script, self.sequence) = (previous, index, script, sequence)
        }
    }

    public struct Output: Equatable, Sendable {
        public var value: UInt64
        public var script: Data

        public init(value: UInt64, script: Data) { (self.value, self.script) = (value, script) }
    }

    public var version: UInt32 = 2
    public var inputs: [Input]
    public var outputs: [Output]
    public var lockTime: UInt32 = 0

    public init(inputs: [Input], outputs: [Output]) { (self.inputs, self.outputs) = (inputs, outputs) }

    /// The id in internal byte order: double SHA-256 of the transaction without witnesses. What an input names.
    public var hash: Data { Self.dsha256(serialized(witness: false)) }
    /// The id explorers show.
    public var id: String { Data(hash.reversed()).hex }

    /// Witnesses are written only when some input has one (BIP-144).
    public func serialized(witness: Bool = true) -> Data {
        let segwit = witness && inputs.contains { !$0.witness.isEmpty }
        var d = Self.le(version)
        if segwit { d += Data([0x00, 0x01]) }
        d += Self.varInt(inputs.count)
        for i in inputs { d += i.previous + Self.le(i.index) + Self.varInt(i.script.count) + i.script + Self.le(i.sequence) }
        d += Self.varInt(outputs.count)
        for o in outputs { d += Self.le(o.value) + Self.varInt(o.script.count) + o.script }
        if segwit { for i in inputs { d += Self.varInt(i.witness.count); for item in i.witness { d += Self.varInt(item.count) + item } } }
        return d + Self.le(lockTime)
    }

    /// Weight / 4, rounded up (BIP-141): what the fee rate is counted on.
    public var vsize: Int {
        let base = serialized(witness: false).count, total = serialized().count
        return (base * 3 + total + 3) / 4
    }

    /// BIP-143's digest for input `i` spending a P2WPKH output worth `value` that pays `pubKeyHash`, SIGHASH_ALL. The
    /// amount is inside it: a coin claimed at another value makes a signature no node accepts.
    public func sighash(_ i: Int, pubKeyHash: Data, value: UInt64) -> Data {
        let prevouts = Self.dsha256(inputs.reduce(Data()) { $0 + $1.previous + Self.le($1.index) })
        let sequences = Self.dsha256(inputs.reduce(Data()) { $0 + Self.le($1.sequence) })
        let outs = Self.dsha256(outputs.reduce(Data()) { $0 + Self.le($1.value) + Self.varInt($1.script.count) + $1.script })
        let code = Data([0x19, 0x76, 0xa9, 0x14]) + pubKeyHash + Data([0x88, 0xac])
        var pre = Self.le(version) + prevouts + sequences + inputs[i].previous + Self.le(inputs[i].index)
        pre += code + Self.le(value) + Self.le(inputs[i].sequence) + outs + Self.le(lockTime) + Self.le(UInt32(1))
        return Self.dsha256(pre)
    }

    /// Signs every input as a P2WPKH spend of `privateKey`'s coins, input i worth `values[i]`: a DER signature (low S,
    /// RFC 6979, from libsecp256k1) with SIGHASH_ALL, and the compressed key.
    public mutating func signP2WPKH(privateKey: Data, values: [UInt64]) throws {
        try signP2WPKH(keys: Array(repeating: privateKey, count: inputs.count), values: values)
    }

    /// Each input signed with its own key (coins at different addresses of the wallet), in the inputs' order.
    public mutating func signP2WPKH(keys: [Data], values: [UInt64]) throws {
        guard values.count == inputs.count, keys.count == inputs.count else { throw WalletError("A key and a value for every coin spent.") }
        for i in inputs.indices {
            let key = try P256K.Signing.PrivateKey(dataRepresentation: keys[i])
            let digest = sighash(i, pubKeyHash: BitcoinAccount.hash160(key.publicKey.dataRepresentation), value: values[i])
            let signature = try key.signature(for: HashDigest(Array(digest))).derRepresentation
            inputs[i].script = Data()
            inputs[i].witness = [signature + Data([0x01]), key.publicKey.dataRepresentation]
        }
    }

    /// Input `i` carries a valid P2WPKH signature (SIGHASH_ALL) by `publicKey` over this very transaction, spending a coin
    /// worth `value`: what a replacement's signer checks of the transaction it replaces (one it signed itself).
    public func signedP2WPKH(_ i: Int, by publicKey: Data, value: UInt64) -> Bool {
        guard inputs.indices.contains(i), inputs[i].witness.count == 2, inputs[i].witness[1] == publicKey, inputs[i].script.isEmpty,
              inputs[i].witness[0].last == 0x01,
              let key = try? P256K.Signing.PublicKey(dataRepresentation: publicKey, format: .compressed),
              let signature = try? P256K.Signing.ECDSASignature(derRepresentation: inputs[i].witness[0].dropLast()),
              let digest = try? HashDigest(Array(sighash(i, pubKeyHash: BitcoinAccount.hash160(publicKey), value: value))) else { return false }
        return key.isValidSignature(signature, for: digest)
    }

    /// A transaction from its raw bytes, with or without witnesses; anything left over or cut short is refused.
    public static func parse(_ raw: Data) throws -> BitcoinTransaction {
        var r = Reader(bytes: [UInt8](raw))
        let version: UInt32 = try r.le()
        var segwit = false
        if r.peek(2) == [0x00, 0x01] { segwit = true; r.at += 2 }
        var inputs: [Input] = []
        for _ in 0..<(try r.count()) {
            let previous = Data(try r.take(32)), index: UInt32 = try r.le()
            let script = Data(try r.take(try r.count()))
            inputs.append(Input(previous: previous, index: index, script: script, sequence: try r.le()))
        }
        var outputs: [Output] = []
        for _ in 0..<(try r.count()) {
            let value: UInt64 = try r.le()
            outputs.append(Output(value: value, script: Data(try r.take(try r.count()))))
        }
        if segwit {
            for i in inputs.indices {
                inputs[i].witness = try (0..<(try r.count())).map { _ in Data(try r.take(try r.count())) }
            }
        }
        let lockTime: UInt32 = try r.le()
        guard r.at == r.bytes.count, !inputs.isEmpty || segwit else { throw WalletError("Not a Bitcoin transaction: bytes left over.") }
        var tx = BitcoinTransaction(inputs: inputs, outputs: outputs)
        (tx.version, tx.lockTime) = (version, lockTime)
        return tx
    }

    struct Reader {
        let bytes: [UInt8]
        var at = 0
        func peek(_ n: Int) -> [UInt8] { at + n <= bytes.count ? Array(bytes[at..<at + n]) : [] }
        mutating func take(_ n: Int) throws -> ArraySlice<UInt8> {
            guard n >= 0, at + n <= bytes.count else { throw WalletError("Not a Bitcoin transaction: it ends too soon.") }
            defer { at += n }
            return bytes[at..<at + n]
        }
        mutating func le<T: FixedWidthInteger>() throws -> T {
            try take(MemoryLayout<T>.size).reversed().reduce(T(0)) { $0 << 8 | T($1) }
        }
        /// A CompactSize count, held to what the bytes left could hold.
        mutating func count() throws -> Int {
            let first: UInt8 = try le()
            let n: UInt64 = switch first {
            case 0xfd: UInt64(try le() as UInt16)
            case 0xfe: UInt64(try le() as UInt32)
            case 0xff: try le()
            default: UInt64(first)
            }
            guard n <= UInt64(bytes.count - at) else { throw WalletError("Not a Bitcoin transaction: a count past its end.") }
            return Int(n)
        }
    }

    static func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }

    static func varInt(_ n: Int) -> Data {
        switch n {
        case ..<0xfd: Data([UInt8(n)])
        case ...0xffff: Data([0xfd]) + le(UInt16(n))
        case ...0xffff_ffff: Data([0xfe]) + le(UInt32(n))
        default: Data([0xff]) + le(UInt64(n))
        }
    }

    static func dsha256(_ d: Data) -> Data { Data(SHA256.hash(data: Data(SHA256.hash(data: d)))) }
}

/// The spend the signer signs, worked out from the coins alone: every coin given, `amount` to the recipient (nil = all of
/// it less the fee), the rest back to the wallet's own address, the fee at `feeRate` sat/vB on the size it will have.
/// A BIP-32 extended public key: an account's compressed key and chain code (m/84'/0'/0'). Its receive addresses
/// (…/0/i) come from it without the seed, so the app shows a new one for every deposit and the signer knows them all.
public struct BitcoinXpub: Equatable, Hashable, Sendable {
    public let key: Data
    public let chain: Data

    public init(key: Data, chain: Data) throws {
        guard key.count == 33, chain.count == 32, (try? P256K.Signing.PublicKey(dataRepresentation: key, format: .compressed)) != nil else {
            throw WalletError("Not an extended public key.")
        }
        (self.key, self.chain) = (key, chain)
    }

    /// The account's from its private key and chain code (Derivation.secp256k1Extended).
    public init(privateKey: Data, chain: Data) throws {
        try self.init(key: try P256K.Signing.PrivateKey(dataRepresentation: privateKey).publicKey.dataRepresentation, chain: chain)
    }

    /// The key, then the chain code, in hex: how the signer keeps it with the wallet.
    public var hex: String { (key + chain).hex }

    public init?(hex: String) {
        guard let d = Data(hex: hex), d.count == 65, let x = try? BitcoinXpub(key: d.prefix(33), chain: d.suffix(32)) else { return nil }
        self = x
    }

    /// BIP-32's public child (CKDpub): non-hardened only, as a public key derives no hardened one.
    public func child(_ index: UInt32) throws -> BitcoinXpub {
        guard index < 0x8000_0000 else { throw WalletError("A public key derives no hardened child.") }
        var data = key
        data.append(contentsOf: withUnsafeBytes(of: index.bigEndian, Array.init))
        let (tweak, next) = Derivation.split(Derivation.hmac(key: chain, data))
        // child = parent + tweak·G; libsecp256k1 refuses a tweak ≥ n or the point at infinity, as BIP-32 requires.
        let pub = try P256K.Signing.PublicKey(dataRepresentation: key, format: .compressed).add(Array(tweak))
        return try BitcoinXpub(key: pub.dataRepresentation, chain: next)
    }

    /// The receive addresses `range` of this account key (…/0/i), in order.
    public func receive(_ range: Range<UInt32>) throws -> [String] {
        let external = try child(0)
        return try range.map { BitcoinAccount.address(publicKey: try external.child($0).key) }
    }

    /// The public key of receive address `index`.
    public func receiveKey(_ index: UInt32) throws -> Data { try child(0).child(index).key }
}

public enum BitcoinSpend {
    /// Below this an output is dust most nodes won't relay (546 sat, Bitcoin Core's line for any output kind).
    public static let dust: UInt64 = 546
    /// All the bitcoin there will ever be, in satoshis: no coin, amount or sum is larger.
    public static let supply: UInt64 = 2_100_000_000_000_000

    /// The highest fee rate the signer signs: above the peaks of 2023–24 (~500 sat/vB for hours). A higher one is a
    /// mistake or an app trying to burn the coins as fee.
    public static let maxFeeRate: UInt64 = 500

    /// The coins as the signer counts them: each from the whole transaction that made it — its id worked out from those
    /// bytes, its value and script read there — and each paying `owner`, this wallet's own script. The same coin twice,
    /// an index past the outputs or a coin of someone else's is refused.
    public static func read(_ coins: [(transaction: Data, index: UInt32)], paying owner: Data) throws -> [(previous: Data, index: UInt32, value: UInt64)] {
        try read(coins.map { ($0.transaction, $0.index, owner) })
    }

    /// Each coin paying its own `owner` script: coins at the wallet's different receive addresses.
    public static func read(_ coins: [(transaction: Data, index: UInt32, owner: Data)]) throws -> [(previous: Data, index: UInt32, value: UInt64)] {
        var seen = Set<Data>()
        return try coins.map { c in
            let made = try BitcoinTransaction.parse(c.transaction)
            guard Int(c.index) < made.outputs.count else { throw WalletError("A coin's output isn't in its transaction.") }
            let output = made.outputs[Int(c.index)]
            guard output.value <= supply else { throw WalletError("A coin worth more than all the bitcoin there is.") }
            guard output.script == c.owner else { throw WalletError("A coin to spend isn't this wallet's: it pays another address.") }
            guard seen.insert(made.hash + BitcoinTransaction.le(c.index)).inserted else { throw WalletError("The same coin is in the spend twice.") }
            return (made.hash, c.index, output.value)
        }
    }

    public struct Plan: Equatable, Sendable {
        public var transaction: BitcoinTransaction
        public var values: [UInt64]
        public var sent: UInt64
        public var fee: UInt64
        /// What comes back to the wallet; 0 when the rest was too small to keep and went to the fee.
        public var change: UInt64
    }

    /// `coins`: (id in internal order, output index, value). Throws when they can't pay `amount` and the fee, or what's
    /// sent or kept would be dust.
    public static func plan(coins: [(previous: Data, index: UInt32, value: UInt64)], to script: Data, amount: UInt64?,
                            change own: Data, feeRate: UInt64) throws -> Plan {
        guard !coins.isEmpty else { throw WalletError("No bitcoin to send: the address has no confirmed coins.") }
        guard (1...maxFeeRate).contains(feeRate) else { throw WalletError("A fee of \(feeRate) sat/vB is past the \(maxFeeRate) ihatecrypto signs.") }
        guard coins.count <= 1_000, coins.allSatisfy({ $0.value <= supply }), (amount ?? 0) <= supply else {
            throw WalletError("More bitcoin than there is: nothing was signed.")
        }
        let total = coins.reduce(UInt64(0)) { $0 + $1.value }   // ≤ 1,000 × the supply: far from UInt64's end
        let inputs = coins.map { BitcoinTransaction.Input(previous: $0.previous, index: $0.index) }
        // The size with the largest signature there can be (72 bytes DER + the sighash byte): the fee never comes short.
        func fee(_ outputs: [BitcoinTransaction.Output]) -> UInt64 {
            var t = BitcoinTransaction(inputs: inputs, outputs: outputs)
            for i in t.inputs.indices { t.inputs[i].witness = [Data(count: 73), Data(count: 33)] }
            return UInt64(t.vsize) * feeRate
        }
        func done(_ outputs: [BitcoinTransaction.Output], sent: UInt64, fee: UInt64, change: UInt64) -> Plan {
            Plan(transaction: BitcoinTransaction(inputs: inputs, outputs: outputs), values: coins.map(\.value), sent: sent, fee: fee, change: change)
        }
        guard let amount else {
            let f = fee([.init(value: 0, script: script)])
            guard total > f, total - f >= dust else {
                throw WalletError("\(BitcoinAccount.btc(total)) BTC doesn't cover the network fee of \(BitcoinAccount.btc(f)) BTC.")
            }
            return done([.init(value: total - f, script: script)], sent: total - f, fee: f, change: 0)
        }
        guard amount >= dust else { throw WalletError("Bitcoin sends start at \(dust) sat (\(BitcoinAccount.btc(dust)) BTC).") }
        let withChange = fee([.init(value: amount, script: script), .init(value: 0, script: own)])
        if total >= amount + withChange, total - amount - withChange >= dust {
            let change = total - amount - withChange
            return done([.init(value: amount, script: script), .init(value: change, script: own)], sent: amount, fee: withChange, change: change)
        }
        // The rest is dust or less: it goes to the fee with no change output.
        let alone = fee([.init(value: amount, script: script)])
        guard total >= amount + alone else {
            throw WalletError("\(BitcoinAccount.btc(total)) BTC is less than \(BitcoinAccount.btc(amount)) and the network fee of \(BitcoinAccount.btc(alone)) BTC.")
        }
        return done([.init(value: amount, script: script)], sent: amount, fee: total - amount, change: 0)
    }
}

extension BitcoinSpend {
    public struct Bump: Equatable, Sendable {
        public var transaction: BitcoinTransaction
        public var fee: UInt64
        public var oldFee: UInt64
    }

    /// A replacement (BIP-125) for `old`, the wallet's own send still waiting: the same coins (`spent`, in its inputs'
    /// order, each paying `owners[i]`), every output that isn't the change (`own`) exactly as it was, the higher fee taken
    /// from the change alone — which goes when what's left would be dust. Every input of `old` must carry this wallet's own
    /// signature for its coin: only a transaction the signer signed before is ever replaced, never one the app made up.
    public static func bump(_ old: BitcoinTransaction, spent: [(previous: Data, index: UInt32, value: UInt64)], owners: [Data],
                            change own: Data, feeRate: UInt64) throws -> Bump {
        guard (1...maxFeeRate).contains(feeRate) else { throw WalletError("A fee of \(feeRate) sat/vB is past the \(maxFeeRate) ihatecrypto signs.") }
        guard !spent.isEmpty, old.inputs.count == spent.count, owners.count == spent.count else {
            throw WalletError("The coins must be the ones the send spends, in its order.")
        }
        for (i, input) in old.inputs.enumerated() {
            guard input.previous == spent[i].previous, input.index == spent[i].index else { throw WalletError("The coins must be the ones the send spends, in its order.") }
            guard input.sequence < 0xffff_fffe else { throw WalletError("That send didn't allow a replacement: it waits for its block as it is.") }
            let key = input.witness.count == 2 ? input.witness[1] : Data()
            guard BitcoinAccount.p2wpkh(BitcoinAccount.hash160(key)) == owners[i], old.signedP2WPKH(i, by: key, value: spent[i].value) else {
                throw WalletError("The transaction to speed up isn't one this wallet signed: nothing was signed.")
            }
        }
        let total = spent.reduce(UInt64(0)) { $0 + $1.value }, out = old.outputs.reduce(UInt64(0)) { $0 + $1.value }
        guard total >= out else { throw WalletError("The send pays out more than its coins hold.") }
        let oldFee = total - out
        let changes = old.outputs.indices.filter { old.outputs[$0].script == own }
        guard changes.count == 1, let c = changes.first else { throw WalletError("That send has no change to pay a higher fee from: nothing was signed.") }
        let oldRate = (oldFee + UInt64(old.vsize) - 1) / UInt64(old.vsize)
        guard feeRate > oldRate else { throw WalletError("\(feeRate) sat/vB isn't more than the send's own \(oldRate) sat/vB.") }
        var tx = BitcoinTransaction(inputs: old.inputs.map { .init(previous: $0.previous, index: $0.index) }, outputs: old.outputs)
        tx.version = old.version
        tx.lockTime = old.lockTime
        // The size with the largest signatures there can be, and BIP-125's rule: the new fee pays for its own size at
        // the minimum relay rate (1 sat/vB) on top of the old one.
        func least(_ t: BitcoinTransaction) -> UInt64 {
            var t = t
            for i in t.inputs.indices { t.inputs[i].witness = [Data(count: 73), Data(count: 33)] }
            return max(UInt64(t.vsize) * feeRate, oldFee + UInt64(t.vsize))
        }
        var fee = least(tx)
        let change = old.outputs[c].value
        if change >= fee - oldFee + dust {
            tx.outputs[c].value = change - (fee - oldFee)
        } else {
            // What's left of the change would be dust: all of it goes to the fee.
            tx.outputs.remove(at: c)
            fee = oldFee + change
            guard fee >= least(tx) else { throw WalletError("The change can't pay \(feeRate) sat/vB: nothing was signed.") }
        }
        return Bump(transaction: tx, fee: fee, oldFee: oldFee)
    }
}

/// RIPEMD-160 (Dobbertin, Bosselaers, Preneel, 1996): only for Bitcoin's HASH160. CryptoKit has none.
enum RIPEMD160 {
    static func hash(_ message: Data) -> Data {
        var h: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
        var m = [UInt8](message)
        let bits = UInt64(m.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in 0..<8 { m.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt64(i)))) }
        for block in stride(from: 0, to: m.count, by: 64) {
            let x = (0..<16).map { i in (0..<4).reduce(UInt32(0)) { $0 | UInt32(m[block + 4 * i + $1]) << (8 * UInt32($1)) } }
            var (al, bl, cl, dl, el) = (h[0], h[1], h[2], h[3], h[4])
            var (ar, br, cr, dr, er) = (h[0], h[1], h[2], h[3], h[4])
            for j in 0..<80 {
                var t = rotl(al &+ f(j, bl, cl, dl) &+ x[r[j]] &+ k[j / 16], s[j]) &+ el
                (al, el, dl, cl, bl) = (el, dl, rotl(cl, 10), bl, t)
                t = rotl(ar &+ f(79 - j, br, cr, dr) &+ x[rr[j]] &+ kr[j / 16], sr[j]) &+ er
                (ar, er, dr, cr, br) = (er, dr, rotl(cr, 10), br, t)
            }
            (h[0], h[1], h[2], h[3], h[4]) = (h[1] &+ cl &+ dr, h[2] &+ dl &+ er, h[3] &+ el &+ ar, h[4] &+ al &+ br, h[0] &+ bl &+ cr)
        }
        return Data(h.flatMap { v in (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } })
    }

    static func rotl(_ x: UInt32, _ n: Int) -> UInt32 { x << UInt32(n) | x >> UInt32(32 - n) }

    static func f(_ j: Int, _ x: UInt32, _ y: UInt32, _ z: UInt32) -> UInt32 {
        switch j {
        case 0..<16: x ^ y ^ z
        case 16..<32: (x & y) | (~x & z)
        case 32..<48: (x | ~y) ^ z
        case 48..<64: (x & z) | (y & ~z)
        default: x ^ (y | ~z)
        }
    }

    static let k: [UInt32] = [0x0000_0000, 0x5a82_7999, 0x6ed9_eba1, 0x8f1b_bcdc, 0xa953_fd4e]
    static let kr: [UInt32] = [0x50a2_8be6, 0x5c4d_d124, 0x6d70_3ef3, 0x7a6d_76e9, 0x0000_0000]
    static let r = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
                    7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
                    3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
                    1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
                    4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13]
    static let rr = [5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
                     6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
                     15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
                     8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
                     12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11]
    static let s = [11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
                    7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
                    11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
                    11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
                    9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6]
    static let sr = [8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
                     9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
                     9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
                     15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
                     8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11]
}

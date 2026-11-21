import CryptoKit
import Foundation
import WalletCore

/// The Ledger Bitcoin app (app-bitcoin-new, its protocol v2): the device asks the computer for what it needs while it
/// works — a preimage, a Merkle proof — and checks every answer against the commitments it was given, so nothing the
/// computer says changes what the person approves on its screen.
enum LedgerMerkle {
    /// SHA-256(0x00 ‖ element): a leaf.
    static func leaf(_ element: Data) -> Data { Data(SHA256.hash(data: Data([0x00]) + element)) }
    /// SHA-256(0x01 ‖ left ‖ right): a node.
    static func node(_ left: Data, _ right: Data) -> Data { Data(SHA256.hash(data: Data([0x01]) + left + right)) }
    /// The largest power of two below `n` (n ≥ 2): the left subtree's size, as in RFC 6962.
    static func split(_ n: Int) -> Int { var p = 1; while p * 2 < n { p *= 2 }; return p }

    static func root(_ leaves: [Data]) -> Data {
        switch leaves.count {
        case 0: return Data(count: 32)
        case 1: return leaves[0]
        default:
            let k = split(leaves.count)
            return node(root(Array(leaves.prefix(k))), root(Array(leaves.dropFirst(k))))
        }
    }

    /// The siblings from leaf `i` up to the root.
    static func proof(_ leaves: [Data], _ i: Int) -> [Data] {
        guard leaves.count > 1 else { return [] }
        let k = split(leaves.count)
        return i < k ? proof(Array(leaves.prefix(k)), i) + [root(Array(leaves.dropFirst(k)))]
                     : proof(Array(leaves.dropFirst(k)), i - k) + [root(Array(leaves.prefix(k)))]
    }
}

/// What the computer answers while the Bitcoin app works: the preimages and lists (as Merkle trees) it was told about,
/// and what the device hands back (YIELD: a signature).
final class LedgerBitcoinClient {
    private(set) var preimages: [Data: Data] = [:]
    private(set) var trees: [Data: [Data]] = [:]
    private var queue: [Data] = []
    private(set) var yielded: [Data] = []

    func preimage(_ p: Data) { preimages[Data(SHA256.hash(data: p))] = p }

    /// A list the device reads by its Merkle root: each element's leaf preimage (0x00 ‖ element) and the tree.
    func list(_ elements: [Data]) {
        for e in elements { preimage(Data([0x00]) + e) }
        let leaves = elements.map(LedgerMerkle.leaf)
        trees[LedgerMerkle.root(leaves)] = leaves
    }

    /// A PSBT map as the device reads it: its keys and its values, each a list, in the keys' byte order.
    func map(_ entries: [(key: Data, value: Data)]) {
        let sorted = entries.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        list(sorted.map(\.key))
        list(sorted.map(\.value))
    }

    /// A map's commitment: the number of keys, the keys' root, the values' root.
    static func commitment(_ entries: [(key: Data, value: Data)]) -> Data {
        let sorted = entries.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        return varint(sorted.count) + LedgerMerkle.root(sorted.map { LedgerMerkle.leaf($0.key) }) + LedgerMerkle.root(sorted.map { LedgerMerkle.leaf($0.value) })
    }

    func answer(_ request: Data) throws -> Data {
        let r = [UInt8](request)
        guard let command = r.first else { throw LedgerError("The Bitcoin app asked for nothing.") }
        var at = 1
        func take(_ n: Int) throws -> Data {
            guard at + n <= r.count else { throw LedgerError("The Bitcoin app's request was cut short.") }
            defer { at += n }
            return Data(r[at..<(at + n)])
        }
        func readVarint() throws -> Int {
            let first = try take(1)[0]
            switch first {
            case 0xfd: return Int(try take(2).reversed().reduce(0) { $0 << 8 | Int($1) })
            case 0xfe: return Int(try take(4).reversed().reduce(0) { $0 << 8 | Int($1) })
            case 0xff: throw LedgerError("The Bitcoin app asked for a list too long.")
            default: return Int(first)
            }
        }
        switch command {
        case 0x10:   // YIELD: a result handed out while the command goes on
            yielded.append(Data(r.dropFirst()))
            return Data()
        case 0x40:   // GET_PREIMAGE: 0x00, then the hash
            guard try take(1)[0] == 0 else { throw LedgerError("The Bitcoin app asked for a preimage in a way ihatecrypto doesn't know.") }
            let hash = try take(32)
            guard let p = preimages[hash] else { throw LedgerError("The Bitcoin app asked for data ihatecrypto didn't give it.") }
            let length = Self.varint(p.count), room = 255 - length.count - 1, n = min(room, p.count)
            queue += p.dropFirst(n).map { Data([$0]) }
            return length + Data([UInt8(n)]) + p.prefix(n)
        case 0x41:   // GET_MERKLE_LEAF_PROOF: root, size, index
            let root = try take(32), size = try readVarint(), index = try readVarint()
            guard let leaves = trees[root], leaves.count == size, index < size else { throw LedgerError("The Bitcoin app asked for a list ihatecrypto doesn't have.") }
            let proof = LedgerMerkle.proof(leaves, index), n = min((255 - 32 - 1 - 1) / 32, proof.count)
            queue += proof.dropFirst(n)
            return leaves[index] + Data([UInt8(proof.count), UInt8(n)]) + proof.prefix(n).reduce(Data(), +)
        case 0x42:   // GET_MERKLE_LEAF_INDEX: root, leaf hash
            let root = try take(32), hash = try take(32)
            guard let leaves = trees[root] else { throw LedgerError("The Bitcoin app asked for a list ihatecrypto doesn't have.") }
            if let i = leaves.firstIndex(of: hash) { return Data([1]) + Self.varint(i) }
            return Data([0]) + Self.varint(0)
        case 0xa0:   // GET_MORE_ELEMENTS: what didn't fit in the last answer, all of one size
            guard let size = queue.first?.count, size > 0, queue.allSatisfy({ $0.count == size }) else { throw LedgerError("The Bitcoin app asked for more than there is.") }
            let n = min(queue.count, 253 / size), out = queue.prefix(n)
            queue.removeFirst(n)
            return Data([UInt8(n), UInt8(size)]) + out.reduce(Data(), +)
        default:
            throw LedgerError("The Bitcoin app asked for something ihatecrypto doesn't know (0x\(String(command, radix: 16))).")
        }
    }

    static func varint(_ n: Int) -> Data {
        switch n {
        case ..<0xfd: Data([UInt8(n)])
        case ...0xffff: Data([0xfd, UInt8(n & 0xff), UInt8(n >> 8)])
        default: Data([0xfe]) + withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) }
        }
    }
}

/// The Ledger's BIP-84 account: the master key's fingerprint and the account's extended public key, as the Bitcoin app
/// gives them. Its receive addresses come from it as from the phrase's (BitcoinXpub).
public struct LedgerBitcoinAccount: Codable, Sendable, Equatable {
    public static let path = "m/84'/0'/0'"
    /// The master key's fingerprint, 4 bytes in hex.
    public let fingerprint: String
    /// The account key as the device writes it: «xpub…».
    public let xpub: String

    public init(fingerprint: String, xpub: String) throws {
        guard fingerprint.count == 8, Data(hex: fingerprint) != nil, (try? Self.decode(xpub)) != nil else { throw LedgerError("The Ledger's Bitcoin account key isn't readable.") }
        (self.fingerprint, self.xpub) = (fingerprint, xpub)
    }

    public var key: BitcoinXpub { get throws { try Self.decode(xpub) } }

    /// The key's origin and key, as wallet policies name it: «[73c5da0a/84'/0'/0']xpub…».
    var keyInfo: String { "[\(fingerprint)/84'/0'/0']\(xpub)" }

    /// The BIP-32 path of receive address `index`, as PSBT derivations write it: the fingerprint, then each step little-endian.
    func derivation(_ index: UInt32) -> Data {
        [0x8000_0054, 0x8000_0000, 0x8000_0000, 0, index].reduce(Data(hex: fingerprint) ?? Data()) { $0 + withUnsafeBytes(of: UInt32($1).littleEndian) { Data($0) } }
    }

    /// A base58check «xpub…» (BIP-32's mainnet public version): its chain code and key.
    static func decode(_ xpub: String) throws -> BitcoinXpub {
        guard let raw = try? Base58.decode(xpub), raw.count == 82,
              Data(SHA256.hash(data: Data(SHA256.hash(data: raw.prefix(78))))).prefix(4) == raw.suffix(4),
              raw.prefix(4) == Data([0x04, 0x88, 0xb2, 0x1e]) else { throw LedgerError("Not an extended public key: \(xpub.prefix(8))…") }
        return try BitcoinXpub(key: raw.subdata(in: raw.startIndex + 45 ..< raw.startIndex + 78), chain: raw.subdata(in: raw.startIndex + 13 ..< raw.startIndex + 45))
    }
}

/// The wallet policy of a single-key BIP-84 account (wpkh(@0/**)): one the Bitcoin app knows without registering it.
struct LedgerBitcoinPolicy {
    let account: LedgerBitcoinAccount
    static let template = "wpkh(@0/**)"

    /// Version 2, an empty name, the template's length and hash, one key and the keys' root.
    var serialized: Data {
        let template = Data(Self.template.utf8)
        return Data([0x02, 0x00]) + LedgerBitcoinClient.varint(template.count) + Data(SHA256.hash(data: template))
            + LedgerBitcoinClient.varint(1) + LedgerMerkle.root([LedgerMerkle.leaf(Data(account.keyInfo.utf8))])
    }

    var id: Data { Data(SHA256.hash(data: serialized)) }

    func tell(_ client: LedgerBitcoinClient) {
        client.preimage(serialized)
        client.list([Data(account.keyInfo.utf8)])
        client.preimage(Data(Self.template.utf8))
    }
}

extension LedgerDevice {
    /// A command of the Bitcoin app, answering what it asks until it's done (status 0xE000 = it needs something).
    func bitcoin(_ ins: UInt8, _ data: Data, client: LedgerBitcoinClient = LedgerBitcoinClient(), timeout: TimeInterval = 10) async throws -> Data {
        precondition(data.count <= 255)
        var apdu = Data([0xe1, ins, 0x00, 0x01, UInt8(data.count)]) + data
        while true {
            let reply = try await transport.exchange(apdu, timeout: timeout)
            guard reply.count >= 2 else { throw LedgerError("The Ledger sent an empty reply.") }
            let status = UInt16(reply[reply.endIndex - 2]) << 8 | UInt16(reply[reply.endIndex - 1])
            let body = Data(reply.dropLast(2))
            if status == 0x9000 { return body }
            guard status == 0xe000 else { throw LedgerError.from(status, app: "Bitcoin") }
            let answer = try client.answer(body)
            apdu = Data([0xf8, 0x01, 0x00, 0x00, UInt8(answer.count)]) + answer
        }
    }

    /// The fingerprint of the device's master key and its BIP-84 account key (nothing shown on the device).
    public func bitcoinAccount() async throws -> LedgerBitcoinAccount {
        let fingerprint = try await bitcoin(0x05, Data())
        guard fingerprint.count == 4 else { throw LedgerError("The Bitcoin app didn't give its key's fingerprint.") }
        let xpub = String(decoding: try await bitcoin(0x00, Data([0x00]) + Self.path(LedgerBitcoinAccount.path)), as: UTF8.self)
        return try LedgerBitcoinAccount(fingerprint: fingerprint.hex, xpub: xpub)
    }

    /// Receive address `index` of the account as the device works it out; `show`: on its screen, for the person to
    /// compare, waiting for their OK.
    public func bitcoinAddress(_ account: LedgerBitcoinAccount, index: UInt32, show: Bool = false) async throws -> String {
        let client = LedgerBitcoinClient(), policy = LedgerBitcoinPolicy(account: account)
        policy.tell(client)
        let data = Data([show ? 1 : 0]) + policy.id + Data(count: 32) + Data([0]) + withUnsafeBytes(of: index.bigEndian) { Data($0) }
        return String(decoding: try await bitcoin(0x03, data, client: client, timeout: show ? Self.confirmTimeout : 10), as: UTF8.self)
    }

    /// One spend from the account, as a PSBT (version 2) the device reads piece by piece and shows: every output's
    /// address and amount, the change recognized by its derivation, and the fee. Returns each input's signature (DER and
    /// the sighash byte) with the key that made it.
    public func signBitcoin(_ tx: BitcoinTransaction, inputs: [(previous: Data, value: UInt64, script: Data, address: UInt32)],
                            change: (output: Int, address: UInt32)?, account: LedgerBitcoinAccount) async throws -> [(input: Int, key: Data, signature: Data)] {
        guard inputs.count == tx.inputs.count else { throw LedgerError("Every input needs its coin.") }
        let key = try account.key, external = try key.child(0)
        func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        func le64(_ v: UInt64) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        let global: [(key: Data, value: Data)] = [
            (Data([0x02]), le32(tx.version)), (Data([0x03]), le32(tx.lockTime)),
            (Data([0x04]), LedgerBitcoinClient.varint(tx.inputs.count)), (Data([0x05]), LedgerBitcoinClient.varint(tx.outputs.count)),
            (Data([0xfb]), le32(2)),
        ]
        var inMaps: [[(key: Data, value: Data)]] = []
        for (i, input) in tx.inputs.enumerated() {
            let c = inputs[i], pub = try external.child(c.address).key
            inMaps.append([
                (Data([0x00]), c.previous), (Data([0x01]), le64(c.value) + LedgerBitcoinClient.varint(c.script.count) + c.script),
                (Data([0x03]), le32(1)), (Data([0x06]) + pub, account.derivation(c.address)),
                (Data([0x0e]), input.previous), (Data([0x0f]), le32(input.index)), (Data([0x10]), le32(input.sequence)),
            ])
        }
        var outMaps: [[(key: Data, value: Data)]] = []
        for (j, output) in tx.outputs.enumerated() {
            var m: [(key: Data, value: Data)] = [(Data([0x03]), le64(output.value)), (Data([0x04]), output.script)]
            if let change, change.output == j { m.append((Data([0x02]) + (try external.child(change.address).key), account.derivation(change.address))) }
            outMaps.append(m)
        }
        let client = LedgerBitcoinClient(), policy = LedgerBitcoinPolicy(account: account)
        policy.tell(client)
        client.map(global)
        inMaps.forEach(client.map)
        outMaps.forEach(client.map)
        let ins = inMaps.map(LedgerBitcoinClient.commitment), outs = outMaps.map(LedgerBitcoinClient.commitment)
        client.list(ins)
        client.list(outs)
        let data = LedgerBitcoinClient.commitment(global)
            + LedgerBitcoinClient.varint(ins.count) + LedgerMerkle.root(ins.map(LedgerMerkle.leaf))
            + LedgerBitcoinClient.varint(outs.count) + LedgerMerkle.root(outs.map(LedgerMerkle.leaf))
            + policy.id + Data(count: 32)
        _ = try await bitcoin(0x04, data, client: client, timeout: Self.confirmTimeout)
        // Each yielded: the input's index, the key's length and the key, then the signature.
        return try client.yielded.map { y in
            let b = [UInt8](y)
            guard let n = b.first, n < 0xfd, b.count > 2 else { throw LedgerError("The Bitcoin app's signature isn't readable.") }
            let length = Int(b[1])
            guard b.count > 2 + length else { throw LedgerError("The Bitcoin app's signature isn't readable.") }
            return (Int(n), Data(b[2..<(2 + length)]), Data(b[(2 + length)...]))
        }
    }
}

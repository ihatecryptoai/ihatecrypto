import EVMChain
import ExecutionCore
import Foundation
import IhatecryptoCore
import OneClickKit
import RelayBridge
import SignerAPI
import TxGuard
import WalletCore

/// The Bitcoin network through public Esplora servers (BitcoinAccount.esplora: mempool.space, then Blockstream), no key:
/// the address's balance and coins, the transactions that made them, the fee rate, the broadcast.
public enum Esplora {
    public struct Coin: Sendable, Equatable {
        public let txid: String
        public let vout: UInt32
        public let value: UInt64
        public let confirmed: Bool
    }

    /// Satoshis at an address.
    public struct Balance: Sendable, Equatable {
        /// In blocks.
        public var confirmed: UInt64
        /// What unconfirmed transactions add or take (negative while a send waits for its block).
        public var pending: Int64
        /// What can be spent now: confirmed, less what an unconfirmed transaction already spends, plus the change of this
        /// wallet's own unconfirmed sends (only this wallet can replace those). Someone else's unconfirmed coin waits for
        /// its block: it can still be replaced.
        public var spendable: UInt64
        /// The unconfirmed transactions touching the address (read only when there are some).
        public var waiting: [Waiting] = []
        public static let none = Balance(confirmed: 0, pending: 0, spendable: 0)
        public init(confirmed: UInt64, pending: Int64, spendable: UInt64) { (self.confirmed, self.pending, self.spendable) = (confirmed, pending, spendable) }
    }

    /// `own`: every address of this wallet, for telling its own unconfirmed change from someone else's coin.
    public static func balance(_ address: String, own: Set<String> = []) async throws -> Balance {
        guard let j = try JSONSerialization.jsonObject(with: try await get("/address/\(address)")) as? [String: Any],
              let chain = j["chain_stats"] as? [String: Any], let pool = j["mempool_stats"] as? [String: Any] else {
            throw ExecutionError("The Bitcoin server's answer about \(address) isn't readable.")
        }
        func sats(_ d: [String: Any], _ key: String) -> Int64 { (d[key] as? NSNumber)?.int64Value ?? 0 }
        let confirmed = max(0, sats(chain, "funded_txo_sum") - sats(chain, "spent_txo_sum"))
        let funded = sats(pool, "funded_txo_sum"), spent = sats(pool, "spent_txo_sum")
        // What waits touching it (one more request, only when something does): the change of our own sends is spendable.
        let waiting = sats(pool, "tx_count") > 0 ? (try? await mempool(address, own: own.union([address]))).map { Array($0.values) } ?? [] : []
        let change = Int64(waiting.filter(\.ours).reduce(UInt64(0)) { $0 + $1.value })
        var b = Balance(confirmed: UInt64(confirmed), pending: funded - spent, spendable: UInt64(max(0, confirmed + change - spent)))
        b.waiting = waiting
        return b
    }

    /// An unconfirmed transaction touching one of the wallet's addresses.
    public struct Waiting: Sendable, Equatable {
        public let id: String
        /// Every input spends one of the wallet's own addresses: its own send, which only it can replace.
        public let ours: Bool
        /// Satoshis to the address asked about (a send's change, or a deposit).
        public let value: UInt64
        /// Satoshis to addresses that aren't the wallet's.
        public let out: UInt64
        public let fee: UInt64
        public let vsize: UInt64
        /// The transactions its inputs spend (a waiting one among them is its parent).
        public var spends: [String] = []
        /// The addresses its outputs pay.
        public var pays: [String] = []
        /// sat/vB, rounded up.
        public var rate: UInt64 { vsize > 0 ? (fee + vsize - 1) / vsize : 0 }
    }

    /// The unconfirmed transactions touching `address`, by id; `own`: every address of the wallet.
    public static func mempool(_ address: String, own: Set<String>) async throws -> [String: Waiting] {
        guard let list = try JSONSerialization.jsonObject(with: try await get("/address/\(address)/txs/mempool")) as? [[String: Any]] else {
            throw ExecutionError("The Bitcoin server's list of waiting transactions isn't readable.")
        }
        func sats(_ any: Any?) -> UInt64 { (any as? NSNumber)?.uint64Value ?? 0 }
        var out: [String: Waiting] = [:]
        for t in list {
            guard let id = t["txid"] as? String, let vin = t["vin"] as? [[String: Any]], let vout = t["vout"] as? [[String: Any]], !vin.isEmpty else { continue }
            let ours = vin.allSatisfy { (($0["prevout"] as? [String: Any])?["scriptpubkey_address"] as? String).map(own.contains) ?? false }
            let to = vout.filter { $0["scriptpubkey_address"] as? String == address }.reduce(UInt64(0)) { $0 + sats($1["value"]) }
            let away = vout.filter { !own.contains($0["scriptpubkey_address"] as? String ?? "") }.reduce(UInt64(0)) { $0 + sats($1["value"]) }
            var w = Waiting(id: id, ours: ours, value: to, out: away, fee: sats(t["fee"]), vsize: (sats(t["weight"]) + 3) / 4)
            w.spends = vin.compactMap { $0["txid"] as? String }
            w.pays = vout.compactMap { $0["scriptpubkey_address"] as? String }
            out[id] = w
        }
        return out
    }


    /// Whether an output of `txid` is spent by a transaction still waiting: replacing `txid` would cancel that one.
    /// Asked of the server itself, so an address read that failed can't hide it.
    public static func spentByWaiting(_ txid: String) async throws -> Bool {
        guard let outs = try JSONSerialization.jsonObject(with: try await get("/tx/\(txid)/outspends")) as? [[String: Any]] else {
            throw ExecutionError("The Bitcoin server's answer about \(txid)'s outputs isn't readable.")
        }
        return outs.contains { ($0["spent"] as? Bool) == true && (($0["status"] as? [String: Any])?["confirmed"] as? Bool) != true }
    }

    /// Whether the address ever had a transaction, in a block or waiting: a receive address with one isn't handed out again.
    public static func used(_ address: String) async throws -> Bool {
        guard let j = try JSONSerialization.jsonObject(with: try await get("/address/\(address)")) as? [String: Any] else {
            throw ExecutionError("The Bitcoin server's answer about \(address) isn't readable.")
        }
        func count(_ key: String) -> Int { ((j[key] as? [String: Any])?["tx_count"] as? NSNumber)?.intValue ?? 0 }
        return count("chain_stats") + count("mempool_stats") > 0
    }

    public static func coins(_ address: String) async throws -> [Coin] {
        guard let list = try JSONSerialization.jsonObject(with: try await get("/address/\(address)/utxo")) as? [[String: Any]] else {
            throw ExecutionError("The Bitcoin server's list of coins isn't readable.")
        }
        return list.compactMap { u in
            guard let txid = u["txid"] as? String, let vout = (u["vout"] as? NSNumber)?.uint32Value, let value = (u["value"] as? NSNumber)?.uint64Value
            else { return nil }
            return Coin(txid: txid, vout: vout, value: value, confirmed: (u["status"] as? [String: Any])?["confirmed"] as? Bool ?? false)
        }
    }

    /// The whole transaction, its id checked against the bytes: a server can't hand over another one.
    public static func transaction(_ txid: String) async throws -> Data {
        let hex = String(decoding: try await get("/tx/\(txid)/hex"), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(hex: hex), (try? BitcoinTransaction.parse(raw))?.id == txid else {
            throw ExecutionError("The Bitcoin server sent a transaction that isn't \(txid).")
        }
        return raw
    }

    /// sat/vB for the next blocks: mempool.space's fastest, else Blockstream's estimate for 2 blocks; at least 1.
    public static func feeRate() async throws -> UInt64 {
        if let d = try? await get("/v1/fees/recommended", only: 0),
           let fast = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["fastestFee"] as? NSNumber {
            return max(1, UInt64(fast.doubleValue.rounded(.up)))
        }
        guard let j = try JSONSerialization.jsonObject(with: try await get("/fee-estimates", only: 1)) as? [String: Any],
              let rate = (j["2"] as? NSNumber)?.doubleValue else { throw ExecutionError("No Bitcoin fee estimate now. Nothing was signed.") }
        return max(1, UInt64(rate.rounded(.up)))
    }

    /// Every server refused the transaction itself (an HTTP 4xx): it never reached the network.
    public struct Refused: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Hands the signed transaction to the network: its id, or "" when a server already had it (the other one took it
    /// first, or a retry) — on the network either way. A timeout leaves it unknown: the error, and the journal's entry
    /// stays to be checked.
    public static func broadcast(_ raw: Data) async throws -> String {
        var last: any Error = ExecutionError("No Bitcoin server took the transaction.")
        var refused = 0
        for base in BitcoinAccount.esplora {
            var r = URLRequest(url: URL(string: base + "/tx")!, timeoutInterval: 30)
            r.httpMethod = "POST"
            r.httpBody = Data(raw.hex.utf8)
            do {
                let (data, response) = try await URLSession.shared.data(for: r)
                let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 { return text }
                // «txn-already-in-mempool», «already known», «Transaction already in block chain».
                if text.range(of: "already", options: .caseInsensitive) != nil { return "" }
                if (400..<500).contains(code) { refused += 1 }
                last = ExecutionError("The Bitcoin network refused the transaction: \(text.prefix(200))")
            } catch { last = error }
        }
        if refused == BitcoinAccount.esplora.count { throw Refused(message: last.localizedDescription) }
        throw last
    }

    /// `only`: that server alone (the paths that differ between them).
    static func get(_ path: String, only: Int? = nil) async throws -> Data {
        var last: any Error = ExecutionError("No Bitcoin server answered.")
        for (i, base) in BitcoinAccount.esplora.enumerated() where only == nil || only == i {
            do {
                let (data, response) = try await URLSession.shared.data(for: URLRequest(url: URL(string: base + path)!, timeoutInterval: 20))
                if (response as? HTTPURLResponse)?.statusCode == 200 { return data }
                last = ExecutionError("\(base) answered \((response as? HTTPURLResponse)?.statusCode ?? 0): \(String(decoding: data.prefix(200), as: UTF8.self))")
            } catch { last = error }
        }
        throw last
    }
}

/// One of the wallet's Bitcoin addresses and its place on its account's receive chain (m/84'/0'/0'/0/index): the first
/// (0) takes the buys and the change, the next ones are handed out for deposits.
public struct BitcoinPlace: Sendable, Equatable, Hashable {
    public let address: String
    public let index: UInt32
    public init(_ address: String, index: UInt32) { (self.address, self.index) = (address, index) }
}

/// Native bitcoin at the wallet's own addresses (the signer's, BIP-84): sent to a saved address, bought for USDC and
/// sold for it through NEAR Intents' 1Click. Confirmed coins are spent, and the change of its own waiting sends: an
/// unconfirmed coin from someone else can still be replaced. The change goes back to the first address.
extension Executor {
    /// The coins at the wallet's addresses that can be spent now, each with the transaction that made it (the signer reads
    /// them from those bytes) and the address it's at: the confirmed ones, and the change of this wallet's own sends still
    /// waiting for their block (only this wallet could replace those). For an `amount`, only what pays it with its fee at
    /// `feeRate`: one address's coins when they're enough, else the largest first — every address spent together would
    /// tie all the deposit addresses to each other on chain.
    func bitcoinCoins(_ places: [BitcoinPlace], amount: UInt64? = nil, feeRate: UInt64 = 0) async throws -> [BitcoinCoin] {
        let own = Set(places.map(\.address))
        var spendable: [(coin: Esplora.Coin, place: BitcoinPlace)] = []
        for place in places {
            let all = try await Esplora.coins(place.address)
            let waiting = all.contains { !$0.confirmed } ? try await Esplora.mempool(place.address, own: own) : [:]
            spendable += all.filter { $0.confirmed || waiting[$0.txid]?.ours == true }.map { ($0, place) }
        }
        let chosen = amount.map { Self.chooseCoins(spendable.map { ($0.coin.value, $0.place.index) }, amount: $0, feeRate: feeRate).map { spendable[$0] } } ?? spendable
        var out: [BitcoinCoin] = []
        for c in chosen { out.append(BitcoinCoin(transaction: try await Esplora.transaction(c.coin.txid), index: c.coin.vout, address: c.place.index)) }
        return out
    }

    /// Which coins (by their place in `coins`: value and address) pay `amount` and the fee at `feeRate` with room for a
    /// change output: one address's when they're enough (the smallest such address first), else the largest coins first.
    /// All of them when even that isn't enough (the signer then says how short it is).
    static func chooseCoins(_ coins: [(value: UInt64, address: UInt32)], amount: UInt64, feeRate: UInt64) -> [Int] {
        // A P2WPKH input ≈ 68 vbytes, two outputs and the frame ≈ 73.
        func need(_ inputs: Int) -> UInt64 { amount + feeRate * UInt64(73 + 68 * inputs) + BitcoinSpend.dust }
        func total(_ idx: [Int]) -> UInt64 { idx.reduce(0) { $0 + coins[$1].value } }
        let byAddress = Dictionary(grouping: coins.indices, by: { coins[$0].address })
        if let one = byAddress.values.filter({ total($0) >= need($0.count) }).min(by: { total($0) < total($1) }) {
            // Within that address, as few coins as pay it.
            var picked: [Int] = []
            for i in one.sorted(by: { coins[$0].value > coins[$1].value }) where total(picked) < need(picked.count) { picked.append(i) }
            return picked
        }
        var picked: [Int] = []
        for i in coins.indices.sorted(by: { coins[$0].value > coins[$1].value }) where total(picked) < need(picked.count) { picked.append(i) }
        return total(picked) >= need(picked.count) ? picked : Array(coins.indices)
    }

    /// Each coin's own script, by the address it's at.
    static func owners(_ coins: [BitcoinCoin], _ places: [BitcoinPlace]) throws -> [Data] {
        try coins.map { c in
            guard let place = places.first(where: { $0.index == (c.address ?? 0) }), let script = BitcoinAccount.script(paying: place.address) else {
                throw ExecutionError("A coin isn't at one of this wallet's Bitcoin addresses.")
            }
            return script
        }
    }

    /// The wallet's own sends still waiting for their block, from the waiting transactions of its addresses: what «Speed
    /// up» can replace — one whose change no later send of ours spent yet (replacing it would cancel that one), and with
    /// change at the first address to pay the higher fee from. The lowest fee rate first.
    public static func bumpable(_ waiting: [Esplora.Waiting], first: String) -> [Esplora.Waiting] {
        let ours = Dictionary(waiting.filter(\.ours).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let parents = Set(ours.values.flatMap(\.spends))
        return ours.values.filter { $0.out > 0 && $0.pays.contains(first) && !parents.contains($0.id) }.sorted { $0.rate < $1.rate }
    }

    /// The waiting transactions touching the wallet's addresses, read now.
    static func waiting(_ places: [BitcoinPlace]) async -> [Esplora.Waiting] {
        let own = Set(places.map(\.address))
        var seen: [String: Esplora.Waiting] = [:]
        for place in places {
            guard let found = try? await Esplora.mempool(place.address, own: own) else { continue }
            for (id, w) in found where seen[id] == nil { seen[id] = w }
        }
        return Array(seen.values)
    }

    /// The spend signed and broadcast: the journal has the id before the network does. What went and the fee.
    func bitcoinSpend(_ sats: UInt64?, to recipient: String, from places: [BitcoinPlace], note: String) async throws -> (id: String, sent: UInt64, fee: UInt64) {
        guard let first = places.first(where: { $0.index == 0 }) else { throw ExecutionError("This wallet's first Bitcoin address isn't known. Nothing was signed.") }
        let rate = try await Esplora.feeRate()
        let coins = try await bitcoinCoins(places, amount: sats, feeRate: rate)
        guard !coins.isEmpty else {
            var waiting: Int64 = 0
            for p in places { waiting += (try? await Esplora.balance(p.address))?.pending ?? 0 }
            throw ExecutionError(waiting > 0 ? "The bitcoin at your address isn't confirmed yet: it can be sent after its first confirmation, usually 10–30 minutes. Nothing was signed."
                                             : "There's no bitcoin at your addresses. Nothing was signed.")
        }
        let raw = try await signer.signBitcoin(coins: coins, to: recipient, amount: sats, feeRate: rate, recipients: [recipient])
        // What was signed, read back: every output ours or the recipient's, and the fee from the coins' own values.
        let tx = try BitcoinTransaction.parse(raw)
        guard let pays = BitcoinAccount.script(paying: recipient), let own = BitcoinAccount.script(paying: first.address),
              tx.outputs.allSatisfy({ $0.script == pays || $0.script == own }) else { throw GuardStop("The signed transaction pays someone else. Nothing was sent.") }
        let spent = try BitcoinSpend.read(zip(coins, try Self.owners(coins, places)).map { ($0.transaction, $0.index, $1) }).reduce(UInt64(0)) { $0 + $1.value }
        let sent = tx.outputs.filter { $0.script == pays }.reduce(UInt64(0)) { $0 + $1.value }
        let fee = spent - tx.outputs.reduce(UInt64(0)) { $0 + $1.value }
        try journal.append(.init(chain: "bitcoin", id: tx.id, kind: .signed, note: note))
        try await broadcastBitcoin(raw, id: tx.id)
        return (tx.id, sent, fee)
    }

    /// The broadcast and its journal: confirmed when the network has it, failed when every server refused it (the 1Click
    /// `deposit` it paid is then closed too, so «In transit» doesn't wait on it for a day), left signed when unknown.
    func broadcastBitcoin(_ raw: Data, id: String, deposit: String? = nil) async throws {
        let answer: String
        do { answer = try await Esplora.broadcast(raw) } catch let refused as Esplora.Refused {
            try journal.append(.init(chain: "bitcoin", id: id, kind: .failed, note: refused.message))
            if let deposit { try journal.append(.init(chain: "1click", id: deposit, kind: .failed, note: "the bitcoin was never sent")) }
            throw ExecutionError(refused.message + " Nothing was sent.")
        }
        try journal.append(.init(chain: "bitcoin", id: id, kind: .confirmed, note: "broadcast"))
        guard answer.isEmpty || answer == id else { throw ExecutionError("The network names the transaction \(answer), not \(id): check it at \(Explorer.bitcoinTx(id)).") }
    }

    /// `amount` BTC (nil = all of it less the fee) from the wallet's own addresses to a saved one.
    public func sendBitcoin(_ amount: Decimal?, to recipient: String, from places: [BitcoinPlace], label: String) async throws -> String {
        let sats = try amount.map(Self.sats)
        report("Bitcoin: \(amount.map { "\(Fmt.num($0, maxFraction: 8)) BTC" } ?? "all your bitcoin") from your address to «\(label)».")
        let s = try await bitcoinSpend(sats, to: recipient, from: places, note: "BTC \(amount.map { Fmt.num($0, maxFraction: 8) } ?? "all") to \(label)")
        return "Sent \(BitcoinAccount.btc(s.sent)) BTC to «\(label)» · network fee \(BitcoinAccount.btc(s.fee)) BTC. It confirms in about 10–30 minutes. \(Explorer.bitcoinTx(s.id))"
    }

    /// The fee rate «Speed up» offers for a waiting send: the next blocks' (`market`), at least one above its own.
    public static func bumpRate(_ waiting: Esplora.Waiting, market: UInt64?) -> UInt64 { max(market ?? waiting.rate + 1, waiting.rate + 1) }

    /// A higher fee for the wallet's own send `txid` still waiting, at `rate` sat/vB — the rate its card showed: the signer
    /// replaces it (BIP-125) with the same recipients and the fee taken from its change, after checking it signed that send
    /// itself. Refused for a send whose change a later send of ours spends (it would cancel that one) or that has no change.
    public func bumpBitcoin(_ txid: String, rate: UInt64, from places: [BitcoinPlace]) async throws -> String {
        guard let first = places.first(where: { $0.index == 0 })?.address else { throw ExecutionError("This wallet's first Bitcoin address isn't known. Nothing was signed.") }
        let waiting = await Self.waiting(places)
        guard let found = waiting.first(where: { $0.id == txid && $0.ours }) else { throw ExecutionError("That send isn't waiting any more: it's in a block, or gone. Nothing was signed.") }
        if waiting.contains(where: { $0.ours && $0.spends.contains(txid) }) {
            throw ExecutionError("A later send spends this one's change: speeding this one up would cancel that one. Speed up the later send instead: miners take both for its fee. Nothing was signed.")
        }
        if try await Esplora.spentByWaiting(txid) {
            throw ExecutionError("A transaction still waiting spends this one's output: replacing this one would cancel it. Nothing was signed.")
        }
        guard found.pays.contains(first) else { throw ExecutionError("That send has no change to pay a higher fee from: nothing was signed.") }
        guard rate > found.rate else { throw ExecutionError("The send pays \(found.rate) sat/vB already, not less than the \(rate) the card showed. Nothing was signed.") }
        let original = try await Esplora.transaction(txid)
        let old = try BitcoinTransaction.parse(original)
        // Each coin it spends, read from the transaction that made it, and the wallet address it's at.
        var coins: [BitcoinCoin] = []
        for input in old.inputs {
            let made = try await Esplora.transaction(Data(input.previous.reversed()).hex)
            let script = try BitcoinTransaction.parse(made).outputs[Int(input.index)].script
            guard let place = places.first(where: { BitcoinAccount.script(paying: $0.address) == script }) else {
                throw ExecutionError("That send spends a coin that isn't at one of this wallet's addresses: it can't be sped up here. Nothing was signed.")
            }
            coins.append(BitcoinCoin(transaction: made, index: input.index, address: place.index))
        }
        report("Bitcoin: the send \(txid.prefix(8)) again, at \(rate) sat/vB instead of \(found.rate).")
        let raw = try await signer.bumpBitcoin(original: original, coins: coins, feeRate: rate)
        // Read back: every output to someone else exactly as in the send it replaces.
        let tx = try BitcoinTransaction.parse(raw)
        guard let own = BitcoinAccount.script(paying: first),
              old.outputs.filter({ $0.script != own }) == tx.outputs.filter({ $0.script != own }),
              Set(old.inputs.map { "\($0.previous.hex):\($0.index)" }) == Set(tx.inputs.map { "\($0.previous.hex):\($0.index)" }) else {
            throw GuardStop("The replacement doesn't pay the same recipients from the same coins. Nothing was sent.")
        }
        try journal.append(.init(chain: "bitcoin", id: tx.id, kind: .signed, note: "speed up \(txid)"))
        try await broadcastBitcoin(raw, id: tx.id)
        try journal.append(.init(chain: "bitcoin", id: txid, kind: .failed, note: "replaced by \(tx.id)"))
        // A sale's deposit: 1Click is told the transaction that pays it now, and its entry names it (resolveTransit tells
        // it again from there).
        if let entry = try? journal.inTransit().first(where: { $0.chain == "1click" && $0.note.contains(txid) }) {
            try? journal.append(.init(chain: "1click", id: entry.id, kind: .signed, note: entry.note.replacingOccurrences(of: txid, with: tx.id)))
            try? await OneClick.submitDeposit(txHash: tx.id, depositAddress: entry.id)
        }
        return "Sped up: the send goes again at \(rate) sat/vB, the same recipients, the higher fee from its change. \(Explorer.bitcoinTx(tx.id))"
    }

    /// Native bitcoin for `usdc` through 1Click, to the wallet's own address: the USDC from Solana, or from the EVM
    /// network holding it when Solana is short (nearSource, the rule the card shows). The live quote stays within 1% of
    /// the one shown, and 1Click itself must have the deposit bound to our address, our refund address, the assets and the
    /// amount. Returns once the USDC is sent: 1Click pays the bitcoin out in ≈ 8 minutes, and «In transit» follows it.
    public func buyBitcoin(usdc: Decimal, address: String) async throws -> String {
        guard usdc >= WalletCommand.bitcoinBuyMinimum else {
            throw ExecutionError("Buy bitcoin from \(Fmt.num(WalletCommand.bitcoinBuyMinimum)) USDC: below that 1Click's fixed payout fee of ≈ $1 takes too much.")
        }
        guard AddressCheck.problem(address, network: .bitcoin) == nil else { throw ExecutionError("\(address) isn't a Bitcoin address.") }
        let units = usdc.sixDecimalUnits, btc = OneClick.Asset.across["bitcoin"]![0].id
        let onSolana = Decimal(try await rpc.tokenBalance(owner: wallet.solana, mint: Relay.Currency.solanaUSDC)) / 1_000_000
        let idle = Dictionary(await idleUSDC().map { ($0.net.key, $0.usdc) }, uniquingKeysWith: +)
        let src = Self.nearSource(usdc: usdc, onSolana: onSolana, held: { idle[$0] })
        let origin = src.flatMap { OneClick.Asset.usdc(onEVM: $0.key) } ?? OneClick.Asset.solanaUSDC
        let refundTo = src == nil ? wallet.solana : wallet.evm
        let shown = try await OneClick.quote(dry: true, origin: origin, destination: btc, amount: "\(units)", refundTo: refundTo, recipient: address)
        var envelope = Envelope.approve(input: usdc, quotedOutput: Decimal(string: shown.amountOutFormatted) ?? 0)
        let quote = try await OneClick.quote(dry: false, origin: origin, destination: btc, amount: "\(units)", refundTo: refundTo, recipient: address)
        guard let deposit = quote.depositAddress else { throw ExecutionError("1Click gave no deposit address. Nothing was sent.") }
        envelope.destination = deposit
        let problems = envelope.violations(input: Decimal(string: quote.amountInFormatted) ?? .greatestFiniteMagnitude,
                                           output: Decimal(string: quote.amountOutFormatted) ?? 0, destination: deposit)
        guard problems.isEmpty else { throw ExecutionError("The price moved past what was approved: " + problems.joined(separator: " ") + " Nothing was sent.") }
        let binding = DepositGuard.check(bound: try await OneClick.boundRequest(depositAddress: deposit), recipient: address, refundTo: refundTo,
                                         origin: origin, destination: btc, amount: "\(units)")
        guard binding.ok else { throw GuardStop("The guard stopped the deposit: " + binding.problems.joined(separator: " ")) }
        let from = src?.name ?? "Solana", out = quote.amountOutFormatted
        report("NEAR Intents: \(Fmt.num(usdc)) USDC from \(from) → ≈ \(out) BTC to your Bitcoin address.")
        let tx: String
        if let src {
            try await ensureEVM(src, usdc: units)
            tx = try await sendEVM(src.rpc, to: src.usdc, data: try ERC20.transfer(to: deposit, amount: units),
                                   note: "Send \(Fmt.num(usdc)) USDC to the 1Click deposit for bitcoin", recipients: [deposit])
        } else {
            tx = String(try await sendSolanaUSDC(units, to: deposit, label: "the 1Click deposit").split(separator: "/").last ?? "")
        }
        try journal.append(.init(chain: "1click", id: deposit, kind: .signed, note: "\(Fmt.num(usdc)) USDC → BTC"))
        if !tx.isEmpty { try? await OneClick.submitDeposit(txHash: tx, depositAddress: deposit) }
        let minutes = max(5, (quote.timeEstimate ?? 480) / 60)
        return "Sent \(Fmt.num(usdc)) USDC from \(from) to NEAR Intents: ≈ \(out) BTC lands at your Bitcoin address in about \(minutes) minutes. «In transit» follows it."
    }

    /// Native bitcoin from the wallet's own address → USDC on our Solana address through 1Click; nil = all of it less the
    /// network fee. 1Click must have the deposit bound to our Solana address, our bitcoin address for a refund, the assets
    /// and exactly this amount; the signer builds the transaction to that deposit and asks in person to allow it. Returns
    /// once the bitcoin is broadcast: 1Click swaps after it confirms, ≈ 15–30 minutes, and «In transit» follows it.
    public func sellBitcoin(amount: Decimal?, from places: [BitcoinPlace]) async throws -> String {
        guard let address = places.first(where: { $0.index == 0 })?.address, let own = BitcoinAccount.script(paying: address) else {
            throw ExecutionError("This wallet's first Bitcoin address isn't known. Nothing was signed.")
        }
        // An amount takes only the coins it needs (one address when it can): all of them would cost an input each and tie
        // every deposit address together.
        let rate = try await Esplora.feeRate()
        let coins = try await bitcoinCoins(places, amount: try amount.map(Self.sats), feeRate: rate)
        let held = try BitcoinSpend.read(zip(coins, try Self.owners(coins, places)).map { ($0.transaction, $0.index, $1) })
        guard !held.isEmpty else { throw ExecutionError("There's no bitcoin at your address that can be sold yet: what arrived waits for its first confirmation. Nothing was signed.") }
        // «All»: what's left after the fee of a spend to the largest output script there is (a taproot or P2WSH deposit),
        // as an exact amount 1Click quotes. A smaller deposit script leaves a few satoshis more to the fee.
        let sats: UInt64 = try amount.map(Self.sats) ?? BitcoinSpend.plan(coins: held, to: Data(count: 34), amount: nil, change: own, feeRate: rate).sent
        guard sats >= WalletCommand.bitcoinSaleMinimum else {
            throw ExecutionError("Sell bitcoin from \(BitcoinAccount.btc(WalletCommand.bitcoinSaleMinimum)) BTC: 1Click takes no less. Nothing was signed.")
        }
        let btc = OneClick.Asset.across["bitcoin"]![0].id, usdc = OneClick.Asset.solanaUSDC
        let shown = try await OneClick.quote(dry: true, origin: btc, destination: usdc, amount: "\(sats)", refundTo: address, recipient: wallet.solana, minutes: 120)
        var envelope = Envelope.approve(input: Decimal(sats) / 100_000_000, quotedOutput: Decimal(string: shown.amountOutFormatted) ?? 0)
        let quote = try await OneClick.quote(dry: false, origin: btc, destination: usdc, amount: "\(sats)", refundTo: address, recipient: wallet.solana, minutes: 120)
        guard let deposit = quote.depositAddress, AddressCheck.problem(deposit, network: .bitcoin) == nil else {
            throw ExecutionError("1Click gave no Bitcoin deposit address. Nothing was sent.")
        }
        envelope.destination = deposit
        let problems = envelope.violations(input: Decimal(string: quote.amountInFormatted) ?? .greatestFiniteMagnitude,
                                           output: Decimal(string: quote.amountOutFormatted) ?? 0, destination: deposit)
        guard problems.isEmpty else { throw ExecutionError("The price moved past what was approved: " + problems.joined(separator: " ") + " Nothing was sent.") }
        let binding = DepositGuard.check(bound: try await OneClick.boundRequest(depositAddress: deposit), recipient: wallet.solana, refundTo: address,
                                         origin: btc, destination: usdc, amount: "\(sats)")
        guard binding.ok else { throw GuardStop("The guard stopped the deposit: " + binding.problems.joined(separator: " ")) }
        let out = quote.amountOutFormatted
        report("NEAR Intents: \(BitcoinAccount.btc(sats)) BTC → ≈ \(out) USDC to your Solana address.")
        let raw = try await signer.signBitcoin(coins: coins, to: deposit, amount: sats, feeRate: rate, recipients: [deposit])
        let tx = try BitcoinTransaction.parse(raw)
        guard let pays = BitcoinAccount.script(paying: deposit), tx.outputs.contains(where: { $0.script == pays && $0.value == sats }),
              tx.outputs.allSatisfy({ $0.script == pays || $0.script == own }) else {
            throw GuardStop("The signed transaction doesn't pay the deposit exactly \(BitcoinAccount.btc(sats)) BTC. Nothing was sent.")
        }
        // Signed and checked: the deposit is ours to follow («In transit»), and the transaction's id is known before the network has it.
        try journal.append(.init(chain: "1click", id: deposit, kind: .signed, note: "\(BitcoinAccount.btc(sats)) BTC → USDC, tx \(tx.id)"))
        try journal.append(.init(chain: "bitcoin", id: tx.id, kind: .signed, note: "BTC \(BitcoinAccount.btc(sats)) to the 1Click deposit \(deposit)"))
        try await broadcastBitcoin(raw, id: tx.id, deposit: deposit)
        try? await OneClick.submitDeposit(txHash: tx.id, depositAddress: deposit)
        return "Sent \(BitcoinAccount.btc(sats)) BTC to NEAR Intents: ≈ \(out) USDC lands on Solana after the bitcoin confirms, usually 15–30 minutes. «In transit» follows it. \(Explorer.bitcoinTx(tx.id))"
    }

    /// BTC as whole satoshis: more than 8 decimals is refused, never rounded.
    static func sats(_ btc: Decimal) throws -> UInt64 {
        var scaled = btc * 100_000_000, whole = Decimal()
        NSDecimalRound(&whole, &scaled, 0, .plain)
        guard btc > 0, whole == scaled, whole <= 21_000_000 * 100_000_000 else { throw ExecutionError("\(Fmt.num(btc, maxFraction: 12)) BTC isn't a whole number of satoshis.") }
        return NSDecimalNumber(decimal: whole).uint64Value
    }
}

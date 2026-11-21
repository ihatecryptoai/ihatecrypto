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
        /// What can be spent now: confirmed, less what an unconfirmed transaction already spends (ihatecrypto spends only
        /// confirmed coins, and one a waiting send took is gone).
        public var spendable: UInt64
        public static let none = Balance(confirmed: 0, pending: 0, spendable: 0)
        public init(confirmed: UInt64, pending: Int64, spendable: UInt64) { (self.confirmed, self.pending, self.spendable) = (confirmed, pending, spendable) }
    }

    public static func balance(_ address: String) async throws -> Balance {
        guard let j = try JSONSerialization.jsonObject(with: try await get("/address/\(address)")) as? [String: Any],
              let chain = j["chain_stats"] as? [String: Any], let pool = j["mempool_stats"] as? [String: Any] else {
            throw ExecutionError("The Bitcoin server's answer about \(address) isn't readable.")
        }
        func sats(_ d: [String: Any], _ key: String) -> Int64 { (d[key] as? NSNumber)?.int64Value ?? 0 }
        let confirmed = max(0, sats(chain, "funded_txo_sum") - sats(chain, "spent_txo_sum"))
        return Balance(confirmed: UInt64(confirmed), pending: sats(pool, "funded_txo_sum") - sats(pool, "spent_txo_sum"),
                       spendable: UInt64(max(0, confirmed - sats(pool, "spent_txo_sum"))))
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

/// Native bitcoin at the wallet's own bc1q… address (the signer's, BIP-84): sent to a saved address, bought for USDC and
/// sold for it through NEAR Intents' 1Click. Only confirmed coins are spent: an unconfirmed one from someone else can
/// still be replaced.
extension Executor {
    /// The confirmed coins at `address`, each with the transaction that made it (the signer reads them from those bytes).
    func bitcoinCoins(_ address: String) async throws -> [BitcoinCoin] {
        let coins = try await Esplora.coins(address).filter(\.confirmed)
        var out: [BitcoinCoin] = []
        for c in coins { out.append(BitcoinCoin(transaction: try await Esplora.transaction(c.txid), index: c.vout)) }
        return out
    }

    /// The spend signed and broadcast: the journal has the id before the network does. What went and the fee.
    func bitcoinSpend(_ sats: UInt64?, to recipient: String, from address: String, note: String) async throws -> (id: String, sent: UInt64, fee: UInt64) {
        let coins = try await bitcoinCoins(address)
        guard !coins.isEmpty else {
            let b = try? await Esplora.balance(address)
            throw ExecutionError((b?.pending ?? 0) > 0 ? "The bitcoin at your address isn't confirmed yet: it can be sent after its first confirmation, usually 10–30 minutes. Nothing was signed."
                                                       : "There's no bitcoin at your address \(address). Nothing was signed.")
        }
        let rate = try await Esplora.feeRate()
        let raw = try await signer.signBitcoin(coins: coins, to: recipient, amount: sats, feeRate: rate, recipients: [recipient])
        // What was signed, read back: every output ours or the recipient's, and the fee from the coins' own values.
        let tx = try BitcoinTransaction.parse(raw)
        guard let pays = BitcoinAccount.script(paying: recipient), let own = BitcoinAccount.script(paying: address),
              tx.outputs.allSatisfy({ $0.script == pays || $0.script == own }) else { throw GuardStop("The signed transaction pays someone else. Nothing was sent.") }
        let spent = try BitcoinSpend.read(coins.map { ($0.transaction, $0.index) }, paying: own).reduce(UInt64(0)) { $0 + $1.value }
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

    /// `amount` BTC (nil = all of it less the fee) from the wallet's own address to a saved one.
    public func sendBitcoin(_ amount: Decimal?, to recipient: String, from address: String, label: String) async throws -> String {
        let sats = try amount.map(Self.sats)
        report("Bitcoin: \(amount.map { "\(Fmt.num($0, maxFraction: 8)) BTC" } ?? "all your bitcoin") from your address to «\(label)».")
        let s = try await bitcoinSpend(sats, to: recipient, from: address, note: "BTC \(amount.map { Fmt.num($0, maxFraction: 8) } ?? "all") to \(label)")
        return "Sent \(BitcoinAccount.btc(s.sent)) BTC to «\(label)» · network fee \(BitcoinAccount.btc(s.fee)) BTC. It confirms in about 10–30 minutes. \(Explorer.bitcoinTx(s.id))"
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
    public func sellBitcoin(amount: Decimal?, address: String) async throws -> String {
        guard let own = BitcoinAccount.script(paying: address) else { throw ExecutionError("\(address) isn't a Bitcoin address.") }
        let coins = try await bitcoinCoins(address)
        let held = try BitcoinSpend.read(coins.map { ($0.transaction, $0.index) }, paying: own)
        guard !held.isEmpty else { throw ExecutionError("There's no confirmed bitcoin at your address to sell. Nothing was signed.") }
        let rate = try await Esplora.feeRate()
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

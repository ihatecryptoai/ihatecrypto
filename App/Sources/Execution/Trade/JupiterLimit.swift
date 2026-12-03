import ExecutionCore
import Foundation
import IhatecryptoCore
import JupiterSwap
import SolanaChain
import TxGuard
import WalletCore

/// Limit orders on Jupiter (Trigger v1, JupiterTrigger): the order is an account of the wallet's own on Solana that
/// Jupiter's keepers fill whole when the pool rate reaches it; cancelling it is a transaction of the wallet's own.
extension Executor {
    /// An order worked out: what goes in and what it asks for, raw, and the market now (dollars for one coin, from
    /// Jupiter's quote of this size; nil when it gives none).
    public struct JupiterLimitPlan: Sendable {
        let input: String, output: String
        let making: UInt64, taking: UInt64
        public let market: Decimal?
        /// Whole coins a buy gets or a sale gives, and the dollars on the other side at the limit price.
        public let coins: Decimal
        public let dollars: Decimal
    }

    public func jupiterLimitPlan(sell: Bool, asset: SpotAsset, price: Decimal, amount: Decimal) async throws -> JupiterLimitPlan {
        guard price > 0, amount > 0 else { throw ExecutionError("A limit order needs a price and an amount. Nothing was signed.") }
        guard asset.resolved, asset.mint != SpotAsset.usdc.mint else { throw ExecutionError("Which coin should the order \(sell ? "sell" : "buy")?") }
        let unit = pow(Decimal(10), asset.decimals)
        let coins = sell ? (amount * unit).whole / unit : (amount / price * unit).whole / unit
        let dollars = sell ? (coins * price * 1_000_000).whole / 1_000_000 : amount
        guard coins > 0 else { throw ExecutionError("\(Fmt.num(amount)) is less than one smallest unit of \(asset.symbol). Nothing was signed.") }
        guard dollars >= JupiterTrigger.minimumUSD else {
            throw ExecutionError("Jupiter takes limit orders from \(Fmt.usd(JupiterTrigger.minimumUSD)): this one is \(Fmt.usd(dollars)). Nothing was signed.")
        }
        let usdc = dollars.sixDecimalUnits, raw = NSDecimalNumber(decimal: coins * unit).uint64Value
        let (input, output) = sell ? (asset.mint, SpotAsset.usdc.mint) : (SpotAsset.usdc.mint, asset.mint)
        let (making, taking) = sell ? (raw, usdc) : (usdc, raw)
        // The market as Jupiter quotes this very size now: what the coins sell for, or what the USDC buys.
        let market: Decimal? = await (try? Jupiter.orderQuote(input: input, output: output, amount: making)).flatMap { q in
            guard q.out > 0 else { return nil }
            let out = Decimal(q.out)
            return sell ? out / 1_000_000 / coins : dollars / (out / unit)
        }
        return JupiterLimitPlan(input: input, output: output, making: making, taking: taking, market: market, coins: coins, dollars: dollars)
    }

    /// Opens the order: the market checked, Jupiter's transaction read back (its amounts must be ours), guarded and
    /// simulated (exactly the input leaves), then signed. It rests up to `days` days (nil = 7). `dryRun`: all but the
    /// signature.
    public func jupiterLimitOrder(sell: Bool, asset: SpotAsset, price: Decimal, amount: Decimal, days: Int?, dryRun: Bool = false) async throws -> String {
        let plan = try await jupiterLimitPlan(sell: sell, asset: asset, price: price, amount: amount)
        let name = asset.symbol
        guard let market = plan.market else {
            throw ExecutionError("Jupiter doesn't price \(name) for USDC now, so an order on it may never fill. Nothing was signed.")
        }
        if OrderGuard.fillsAtOnce(sell: sell, price: price, market: market) {
            throw GuardStop("\(name) is ≈ \(Fmt.usd(market)) now: \(sell ? "a sale at" : "a buy at") \(Fmt.usd(price)) would fill at once, as a swap at the market price. Say it as a swap, or pick a price \(sell ? "above" : "below") the market. Nothing was signed.")
        }
        let native = sell && asset.mint == SpotAsset.all[0].mint
        if !native {
            let have = try await rpc.tokenBalance(owner: wallet.solana, mint: plan.input)
            guard plan.making <= have || dryRun else {
                let unit = pow(Decimal(10), sell ? asset.decimals : 6)
                throw ExecutionError("You have \(Fmt.num(Decimal(have) / unit)) \(sell ? name : "USDC") on Solana. The order puts in \(Fmt.num(Decimal(plan.making) / unit)).")
            }
        }
        let ends = Date().addingTimeInterval(TimeInterval((days ?? 7) * 86_400))
        let built = try await JupiterTrigger.createOrder(maker: wallet.solana, input: plan.input, output: plan.output,
                                                          making: plan.making, taking: plan.taking, expiresAt: ends)
        // Read back from the transaction itself: the order it opens must be the one on the card — its amounts, the coin it
        // puts in (account 7) and the one it asks for (account 8), and an end. The guard binds the order to the wallet,
        // not to the card: USDC in for a SOL sale's amount would pass it.
        let message = try SolanaMessage.parse(transaction: built.wire)
        let keys = try await rpc.resolveAccounts(message)
        let opens = message.instructions.filter { $0.programIndex < message.staticKeys.count && message.staticKeys[$0.programIndex] == SolanaGuard.jupiterLimit }
        func key(_ ix: SolanaMessage.Instruction, _ i: Int) -> String? { i < ix.accounts.count && ix.accounts[i] < keys.count ? keys[ix.accounts[i]] : nil }
        guard opens.count == 1, let args = SolanaGuard.jupiterLimitArgs(opens[0].data), args.making == plan.making, args.taking == plan.taking,
              key(opens[0], 7) == plan.input, key(opens[0], 8) == plan.output, args.expires == Int64(ends.timeIntervalSince1970) else {
            throw GuardStop("Jupiter's order transaction isn't the order on the card. Nothing was signed.")
        }
        let lastValid = try await rpc.latestBlockhash().lastValidBlockHeight
        let myIn = try SPL.associatedAccount(owner: wallet.solana, mint: plan.input)
        let myOut = try SPL.associatedAccount(owner: wallet.solana, mint: plan.output)
        // Exactly the amount leaves (SOL itself, wrapped on the way, as lamports); SOL also pays the fee and ≈ 0.004 SOL of
        // rent for the order's accounts, back when it fills or is cancelled.
        let rent: Int64 = 12_000_000
        let changes = try await signAndSend(built.wire, lastValid: lastValid, owners: [myIn: wallet.solana, myOut: wallet.solana],
                                            rules: native ? [] : [(myIn, sell ? name : "USDC", true, -Int64(plan.making))],
                                            note: "Jupiter limit \(sell ? "sell" : "buy") \(Fmt.num(plan.coins, maxFraction: 9)) \(name) at \(price)",
                                            lamportsAtLeast: native ? -(Int64(plan.making) + rent) : -rent, dryRun: dryRun)
        if dryRun { return "Dry run, nothing signed: " + changes.joined(separator: ", ") }
        let what = sell ? "sell \(Fmt.num(plan.coins, maxFraction: 9)) \(name) at \(Fmt.usd(price)) or more"
            : "buy \(Fmt.num(plan.coins, maxFraction: 9)) \(name) at \(Fmt.usd(price)) or less"
        let line = "Jupiter limit order placed: \(what) · \(name) ≈ \(Fmt.usd(market)) now. It rests on Solana until \(Fmt.date(ends)) and fills whole when the price gets there: the \(sell ? "USDC" : name) comes to your wallet, less Jupiter's 0.1%, with no signature then. «show limit orders» shows it, «cancel limit orders» brings back what hasn't filled."
        report(line)
        return line
    }

    /// The wallet's open Jupiter orders as the board shows them (ids «jup:<order account>»).
    public func jupiterLimitOrders() async throws -> [LimitOrderView] { try await jupiterLimitOrderList().map(\.view) }

    func jupiterLimitOrderList() async throws -> [(order: JupiterTrigger.Order, view: LimitOrderView)] {
        var decimals: [String: Int] = [SpotAsset.usdc.mint: 6]
        for a in SpotAsset.all { decimals[a.mint] = a.decimals }
        var out: [(order: JupiterTrigger.Order, view: LimitOrderView)] = []
        for o in try await JupiterTrigger.orders(user: wallet.solana) {
            let sell = o.outputMint == SpotAsset.usdc.mint
            let coinMint = sell ? o.inputMint : o.outputMint
            if decimals[coinMint] == nil, let d = try? await mintDecimals(coinMint) { decimals[coinMint] = d }
            guard let d = decimals[coinMint] else { continue }
            let unit = pow(Decimal(10), d)
            let coins = Decimal(sell ? o.making : o.taking) / unit, usdc = Decimal(sell ? o.taking : o.making) / 1_000_000
            let left = Decimal(o.remainingMaking) / Decimal(o.making == 0 ? 1 : o.making)
            let symbol = (SpotAsset.all + [.cbBTC]).first { $0.mint == coinMint }.map { $0 == SpotAsset.all[1] ? "cbBTC" : $0.symbol } ?? "\(coinMint.prefix(4))…"
            out.append((o, LimitOrderView(id: "jup:" + o.key, sell: sell, coin: symbol, coins: coins, price: coins > 0 ? usdc / coins : 0,
                                          filled: coins * (1 - left), status: "OPEN", until: o.expiresAt, venue: "Jupiter")))
        }
        return out
    }

    /// Closes the wallet's open Jupiter orders (`id` one by its account, else those on `coin`, else all): what they hold
    /// comes back with their rent. Each close is a transaction of the wallet's own, guarded: money only comes back.
    public func cancelJupiterLimits(id: String?, coin: String?, dryRun: Bool = false) async throws -> (done: [String], failed: [String]) {
        let open = try await jupiterLimitOrderList().filter { o in
            // «BTC» on Solana is cbBTC (the board names it so).
            id.map { o.view.id == "jup:" + $0 } ?? (coin == nil || o.view.coin.uppercased() == coin?.uppercased()
                || (coin?.uppercased() == "BTC" && o.view.coin == "cbBTC"))
        }
        var done: [String] = [], failed: [String] = []
        for (order, o) in open {
            let line = "\(o.sell ? "sell" : "buy") \(Fmt.num(o.coins, maxFraction: 9)) \(o.coin) at \(Fmt.usd(o.price)) (Jupiter)"
            do {
                let wire = try await JupiterTrigger.cancelOrder(maker: wallet.solana, order: order.key)
                let lastValid = try await rpc.latestBlockhash().lastValidBlockHeight
                let myIn = try SPL.associatedAccount(owner: wallet.solana, mint: order.inputMint)
                let native = order.inputMint == SpotAsset.all[0].mint
                // Money only comes back: the input account can't go down, SOL only by the fee.
                _ = try await signAndSend(wire, lastValid: lastValid, owners: [myIn: wallet.solana],
                                          rules: native ? [] : [(myIn, "unspent input", true, 0)], note: "cancel Jupiter limit order \(order.key.prefix(4))…",
                                          lamportsAtLeast: -1_000_000, dryRun: dryRun)
                done.append(line)
            } catch {
                failed.append("\(line): \(error.localizedDescription)")
            }
        }
        return (done, failed)
    }

    /// A mint's decimals as the node has them.
    func mintDecimals(_ mint: String) async throws -> Int {
        let supply = try await rpc.call("getTokenSupply", [mint]) as? [String: Any]
        guard let d = (supply?["value"] as? [String: Any])?["decimals"] as? Int else { throw ExecutionError("No decimals for \(mint).") }
        return d
    }
}

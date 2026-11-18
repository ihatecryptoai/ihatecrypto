import DeFiJupiterLend
import DeFiKamino
import DeFiYields
import EVMChain
import ExecutionCore
import Foundation
import HyperliquidSigning
import IhatecryptoCore
import RelayBridge
import TxGuard

/// «Переложи в лучшие ставки»: where the USDC earns now, the plan (`Rebalance.plan`), and with `execute` each move
/// through Solana — out of one place, into the next — by the same checked paths as the single commands.
extension Executor {
    public func rebalance(maxShare: Decimal = 50, execute: Bool) async throws -> (text: String, ready: Bool, plan: Rebalance.Plan) {
        let places = try await rebalancePlaces()
        let plan = Rebalance.plan(places: places, maxShare: maxShare)
        var lines = ["USDC in \(places.filter { $0.amount > 0 }.count) places, at most \(Fmt.pct(maxShare)) per protocol; a move is made only if it pays back within 30 days:"]
        lines += plan.moves.map { "· \($0.from) → \($0.to): \(Fmt.num($0.amount, maxFraction: 2)) USDC, \(Fmt.num($0.fromAPY.rounded(2, .plain)))% → \(Fmt.num($0.toAPY.rounded(2, .plain)))%, +\(Fmt.usd($0.yearlyGain)) a year for ≈ \(Fmt.usd($0.cost))" }
        lines += plan.skipped.map { "· skipped \($0.move.from) → \($0.move.to): \($0.reason)" }
        lines += plan.notes.map { "· " + $0 }
        guard execute, !plan.moves.isEmpty else { return (lines.joined(separator: "\n"), !plan.moves.isEmpty, plan) }
        report(lines.joined(separator: "\n"))
        var done: [String] = []
        for (i, move) in plan.moves.enumerated() {
            let step = "Step \(i + 1) of \(plan.moves.count), \(move.from) → \(move.to)"
            let before = try await rpc.tokenBalance(owner: wallet.solana, mint: Relay.Currency.solanaUSDC)
            let started = Date()
            do {
                try await rebalanceWithdraw(move.from, move.amount, from: places)
            } catch {
                let home = AaveV3.market(place: move.from)?.chainName ?? MorphoVault.vault(place: move.from).flatMap { EVMNetwork.of(chainId: $0.rpc.chainId)?.name }
                let lies = Self.liesAfterWithdrawal((try? journal.entries()) ?? [], since: started,
                                                    home: home.map { "on \($0)" } ?? (move.from.hasPrefix("HLP") ? "on your Hyperliquid balance" : "on your Solana wallet"))
                throw ExecutionError(Self.withdrawStopped(step, from: move.from, error, wentOut: wentOut(since: started), lies: lies) + Self.moved(done))
            }
            // A bridge back delivers a little less than it took: deposit what actually arrived, never more than planned.
            let arrived = Decimal(Int64(try await rpc.tokenBalance(owner: wallet.solana, mint: Relay.Currency.solanaUSDC)) - Int64(before)) / 1_000_000
            let piece = min(move.amount, arrived > 0 ? arrived : move.amount).rounded(2, .down)
            do {
                try await rebalanceDeposit(move.to, piece)
            } catch {
                throw ExecutionError("\(step) stopped after the withdrawal: \(Fmt.num(piece)) USDC is on your Solana wallet, not in \(move.to). \(error.localizedDescription)" + Self.moved(done))
            }
            done.append("\(Fmt.num(piece)) USDC \(move.from) → \(move.to)")
            report("\(step): done.")
        }
        let line = "Rebalanced: \(done.joined(separator: "; ")). About +\(Fmt.usd(plan.yearlyGain)) a year for ≈ \(Fmt.usd(plan.cost)) of costs."
        report(line)
        return (line, false, plan)
    }

    private static func moved(_ done: [String]) -> String { done.isEmpty ? "" : " Already moved: \(done.joined(separator: "; "))." }

    /// What a withdrawal that stopped says. «Before any money left» only when nothing of it went out (the journal): a
    /// withdrawal from HLP or an EVM pool is through before the way back to Solana can fail, and its dollars were said to
    /// be where they no longer were (the 2026-11-18 audit). Gone out, it says where they are (`lies`), and the error's
    /// own «Nothing was signed» is dropped: the withdrawal was.
    static func withdrawStopped(_ step: String, from place: String, _ error: any Error, wentOut: Bool, lies: String) -> String {
        guard wentOut else { return "\(step) stopped before any money left \(place): \(error.localizedDescription)" }
        return "\(step) stopped after the money left \(place): the USDC is \(lies), not in the next place. "
            + error.localizedDescription.replacingOccurrences(of: " Nothing was signed.", with: "")
    }

    /// Where a withdrawal's dollars are once they left their place, by the bridge orders the journal holds since `start`:
    /// with a bridge that was sent and hasn't landed, on Solana when one landed, else still at `home` (the network the
    /// pool is on: a bridge refused before signing leaves them there, not «on their way»).
    static func liesAfterWithdrawal(_ entries: [Journal.Entry], since start: Date, home: String) -> String {
        let bridges = Self.bridgeOrders(entries, since: start)
        if bridges.contains(.signed) { return "with a bridge that was sent, on its way to Solana" }
        return bridges.contains(.settled) ? "on your Solana wallet" : home
    }

    /// How each bridge order signed since `start` stands now (Relay's, 1Click's, a CCTP burn, a LayerZero send): the
    /// last word the journal has on it. `chains`: only these. By chain, not by time alone: the withdrawal before a bridge
    /// often falls in the same second.
    static func bridgeOrders(_ entries: [Journal.Entry], since start: Date, chains: Set<String> = ["relay", "1click", "cctp", "layerzero"]) -> [Journal.Entry.Kind] {
        let from = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))   // the journal keeps whole seconds
        var last: [String: Journal.Entry.Kind] = [:]
        for e in entries where chains.contains(e.chain) && e.at >= from { last["\(e.chain)|\(e.id)"] = e.kind }
        return Array(last.values)
    }

    /// Kamino's first-deposit rent in dollars for the plan: nothing when a position is open already (`rent` 0), and nil
    /// when the rent can't be priced, which keeps Kamino out as a new place. At a price of 0 the rent was free: a move
    /// that never pays it back passed the 30-day test and the card showed no cost (the 2026-11-18 audit).
    static func kaminoEntryCost(rent: Decimal, solPrice: Decimal?) -> Decimal? {
        rent == 0 ? 0 : solPrice.flatMap { $0 > 0 ? rent * $0 : nil }
    }

    /// Every place ihatecrypto can move USDC between, with what is in it, its rate and what getting out and in costs.
    func rebalancePlaces() async throws -> [Rebalance.Place] {
        async let optionsCall = Yields.options(for: "USDC")
        async let vaultsCall = try? JupiterLend.vaults()
        async let jupCall = try? JupiterLend.positions(user: wallet.solana)
        async let kamCall = try? Kamino.positions(wallet: wallet.solana)
        async let evmCall = evmPlaces()
        let options = await optionsCall
        let usdcVault = (await vaultsCall ?? []).first { $0.assetSymbol.uppercased() == "USDC" }
        let jupPositions = await jupCall ?? []
        let jupiter = usdcVault.flatMap { v in jupPositions.first { $0.vault == v.symbol }.map { Decimal($0.assets) / 1_000_000 } } ?? 0
        let kamino = (await kamCall ?? []).filter { $0.symbol.uppercased() == "USDC" }.reduce(0) { $0 + $1.valueUSD }
        let hlp: (equity: Decimal, withdrawable: Decimal, lockedUntil: Date?) = (try? await HyperliquidAccount.vaultEquity(user: wallet.evm, vault: HLGuard.hlpVault)) ?? (0, 0, nil)
        let solPrice = try? await Hyperliquid.markets()["SOL"]?.markPx
        func apy(_ place: String) -> Decimal? { options.first { $0.place == place }?.apy }
        // Estimates, shown as such: Kamino's first deposit opens accounts for ≈ 0.03 SOL of rent at September's rate, less as
        // rent falls (kaminoFirstRent; 0.0176 of it comes back on a full exit); an EVM place's round trip is split half out,
        // half in (EVMPlaces.swift).
        let kaminoRent = kamino > 0 ? 0 : await Self.kaminoFirstRent(rpc)
        var places: [Rebalance.Place] = []
        if let a = apy("Jupiter Lend") { places.append(.init(name: "Jupiter Lend", apy: a, amount: jupiter)) }
        if let a = apy("Kamino Lend"), let cost = Self.kaminoEntryCost(rent: kaminoRent, solPrice: solPrice) {
            places.append(.init(name: "Kamino Lend", apy: a, amount: kamino, entryCost: cost))
        }
        for p in await evmCall {
            places.append(.init(name: p.name, apy: p.apy, amount: p.supplied, exitCost: p.roundTripUSD / 2, entryCost: p.roundTripUSD / 2,
                                protocol: p.protocolName))
        }
        if let a = apy("HLP (Hyperliquid)"), hlp.equity > 0 {
            let locked = hlp.lockedUntil.flatMap { $0 > Date() ? "HLP locks deposits for 4 days, until \(Fmt.date($0))" : nil }
            places.append(.init(name: "HLP (Hyperliquid)", apy: a, amount: hlp.equity, exitCost: Decimal(string: "0.02")!, locked: locked,
                                closed: "HLP takes deposits by its own command («deposit 5 USDC to HLP»): $5 minimum and a 4-day lock"))
        }
        // A vault switched off in Settings › Modules is left alone: nothing moves into it or out of it.
        let modules = Modules.current
        return places.filter { modules.refusal(vault: $0.name) == nil }
    }

    private func rebalanceWithdraw(_ place: String, _ amount: Decimal, from places: [Rebalance.Place]) async throws {
        // Everything that is there goes out whole (no dust, no rounding against the protocol's own accounting).
        let all = places.first { $0.name == place }.map { amount >= $0.amount - Decimal(string: "0.01")! } ?? false
        let asked: Decimal? = all ? nil : amount.rounded(2, .down)
        switch place {
        case "Jupiter Lend": _ = try await lend("USDC", amount: asked, deposit: false)
        case "Kamino Lend": _ = try await kamino("USDC", amount: asked, deposit: false)
        case "HLP (Hyperliquid)":
            // Only what left HLP goes on to Solana: free trading margin and a HIP-3 exchange's stay where they are.
            let before = try await Hyperliquid.balance(user: wallet.evm).withdrawable
            let out = min(asked ?? .greatestFiniteMagnitude, try await HyperliquidAccount.vaultEquity(user: wallet.evm, vault: HLGuard.hlpVault).withdrawable)
            _ = try await hlp(deposit: false, amount: asked)
            // After HLP's withdrawal nothing throws before it's said where the dollars are.
            let user = wallet.evm
            let free = await Self.seen(above: before) { try await Hyperliquid.balance(user: user).withdrawable } ?? before
            let usdc = min(out, free - before).rounded(2, .down)
            guard usdc > 0 else { throw ExecutionError("HLP's withdrawal isn't on the Hyperliquid balance yet, so nothing was bridged. «withdraw to Solana» brings it once it shows.") }
            let sending = Date()
            do { _ = try await withdrawToSolana(usdc: usdc) } catch {
                // It also throws after its transfer to Relay was taken (Relay's status not answering, three minutes gone, a
                // read after it landed): the dollars are with Relay or on Solana then, and «withdraw … to Solana» again
                // would take the same amount of free margin a second time. So the way back is said only when the journal
                // holds no Relay order sent since (one that failed comes back to Hyperliquid), and when it can't be read
                // the error goes as it is.
                let orders = (try? journal.entries()).map { Self.bridgeOrders($0, since: sending, chains: ["relay"]) }
                guard let orders, !orders.contains(where: { $0 != .failed && $0 != .expired }) else { throw error }
                // Not «Nothing was signed»: HLP's withdrawal was. A guard's stop stays a guard's stop.
                let text = error.localizedDescription.replacingOccurrences(of: " Nothing was signed.", with: "")
                    + " The \(Fmt.num(usdc)) USDC is out of HLP, on your Hyperliquid balance: «withdraw \(Fmt.num(usdc)) USDC to Solana» brings it."
                throw error is GuardStop ? GuardStop(text) : ExecutionError(text)
            }
        default:
            if let m = AaveV3.market(place: place) { _ = try await aave(deposit: false, usdc: asked, market: m) }
            else if let v = MorphoVault.vault(place: place) { _ = try await morpho(deposit: false, usdc: asked, vault: v) }
            else { throw ExecutionError("ihatecrypto can't take money out of \(place).") }
        }
    }

    private func rebalanceDeposit(_ place: String, _ amount: Decimal) async throws {
        switch place {
        case "Jupiter Lend": _ = try await lend("USDC", amount: amount, deposit: true)
        // The plan already counted Kamino's first-deposit rent against the move.
        case "Kamino Lend": _ = try await kamino("USDC", amount: amount, deposit: true, acceptRent: true)
        default:
            if let m = AaveV3.market(place: place) { _ = try await aave(deposit: true, usdc: amount, market: m) }
            else if let v = MorphoVault.vault(place: place) { _ = try await morpho(deposit: true, usdc: amount, vault: v) }
            else { throw ExecutionError("ihatecrypto can't put money into \(place) this way.") }
        }
    }
}

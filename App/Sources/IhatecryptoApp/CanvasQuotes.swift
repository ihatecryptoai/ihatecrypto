import DeFiKamino
import EVMChain
import Foundation
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import SwiftUI
import TradeExecution
import WalletCore

// The quotes behind a move's card: swaps, pairs, bridges and limits, asked again while the card waits (Canvases.swift
// draws the card).
extension Workspace {
    /// A Solana token's risks (TokenResearch.SolanaToken.warnings, Token-2022's extensions among them) on its buy's card.
    func boughtTokenWarning(_ c: WalletCommand) -> String? {
        let asset: SpotAsset? = switch c {
        case .buy(let a, _), .jupiterDCA(let a, _, _, _): a
        case .swapOn("solana", _, let to, _), .crossSwap(_, _, let to, "solana", _): spotAssets[to]
        default: nil
        }
        guard let asset, let w = tokenWarnings[asset.mint], !w.isEmpty else { return nil }
        return "\(asset.symbol): " + w.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " ")
    }

    /// `paying`: `ahead` as a buy or a deposit counts it (ChainDollars.paying).
    func drawnRoute(_ command: WalletCommand, ahead: [String: Decimal] = [:], unpriced: Set<String> = [], paying: [String: Decimal] = [:]) -> MoveRoute? {
        // What the steps before leave of a network's dollars, for a step that moves «all» of them.
        func left(_ place: String) -> DollarsAhead { DollarsAhead(by: ahead[place] ?? 0, unpriced: unpriced.contains(place), counted: ahead[place] != nil) }
        return switch command {
        case .withdrawToSolana(let asked): withdrawRoute(asked)
        case .aave(deposit: true, amount: let amount?, network: let net): aaveRoute(amount, network: net, ahead: paying)
        case .aave(deposit: false, amount: let amount, network: let net): backRoute(from: "aave", amount: amount, network: net)
        case .morpho(deposit: true, amount: let amount?, network: let net): aaveRoute(amount, morpho: true, network: net, ahead: paying)
        case .morpho(deposit: false, amount: let amount, network: let net): backRoute(from: "morpho", amount: amount, network: net)
        case .evmToSolana(let net, let amount): backRoute(from: net, amount: amount, network: net, ahead: left(net))
        case .baseToSolana(let amount): backRoute(from: "base", amount: amount, ahead: left("base"))
        case .arbitrumToSolana(let amount): backRoute(from: "arbitrum", amount: amount, ahead: left("arbitrum"))
        case .robinhoodToSolana(let amount): backRoute(from: "robinhood", amount: amount, ahead: left("robinhood"))
        case .solanaTo(let place, let amount?): outRoute(to: place, amount: amount)
        case .buyStock(let symbol, let usdc?): stockRoute(symbol, usdc, ahead: paying)
        case .buyOn(let place, let token, let usdc?, let from): swapRoute(place, token, usdc: usdc, sell: nil, from: from, ahead: paying)
        case .sellOn(let place, let token, let amount, let keep): swapRoute(place, token, usdc: nil, sell: amount, keep: keep)
        case .swapOn(let place, let from, let to, let amount): pairRoute(place, from, to, amount)
        case .crossSwap(let a, let from, let b, let to, let amount): crossRoute(a, from, b, to, amount)
        case .swapPrivately(let a, let from, let b, let to, let amount): privateSwapRoute(command, a, from, b, to, amount)
        case .limitOrder(let sell, let coin, let on, let price, let amount, let usdcOn, let days):
            limitRoute(command, sell: sell, coin: coin, on: on, price: price, amount: amount, usdcOn: usdcOn, days: days)
        case .jupiterLimit(let sell, let a, let price, let amount, let days): jupiterLimitRoute(command, sell: sell, asset: a, price: price, amount: amount, days: days)
        case .limitCancel(let coin): limitCancelRoute(coin)
        case .sweepDust(let under): dustRoute(under)
        case .revokeApproval(let place, let token, let spender, let permit2): revokeRoute(place, token, spender, permit2)
        case .hlSpotBuy(let symbol, let usdc?): hlSpotRoute(symbol, usdc: usdc, sell: nil)
        case .hlSpotSell(let symbol, let amount): hlSpotRoute(symbol, usdc: nil, sell: amount)
        case .sellNear(let asked, let to): sellNearRoute(asked, to: to)
        case .buyNear(let usdc?): buyNearRoute(usdc)
        case .buyBitcoin(let usdc?): buyBitcoinRoute(usdc)
        case .sellBitcoin(let asked): sellBitcoinRoute(asked)
        case .sendBitcoin(let name, let amount): savedEntry(name, network: "bitcoin").map { bitcoinOutRoute(to: $0, amount: amount) }
        case .bumpBitcoin(let id, let rate): bumpBitcoinRoute(id, rate: rate)
        case .sendNear(let name, let asked): nearOutRoute(to: name, amount: asked, close: false)
        case .closeNear(let name): nearOutRoute(to: name, amount: nil, close: true)
        case .sendSol(let name, let amount): solOutRoute(to: name, amount: amount)
        case .sendToken(let name, let token, let amount, let network):
            if let r = try? acrossRecipient(name, token: token, network: network) { acrossRoute(command, r, amount) }
            else { tokenOutRoute(to: name, token: token, amount: amount, network: network) }
        case .agentCreate, .agentFund, .agentSend, .agentFreeze: agentRoute(command)
        case .sendPrivately(let name, let token, let amount, let network):
            (try? privateRecipient(name, token: token, network: network)).map { acrossRoute(command, ($0.entry, $0.symbol, $0.address), amount, privateOn: $0.network) }
        case .pay: payRoute(command)
        case .contractCall: callRoute(command)
        case .multisigCreate, .multisigSend: multisigRoute(command)
        case .bridge(let from, let to, let amount): bridgeRoute(from, to, amount, ahead: left(from))
        case .cctp(let from, let to, let amount): bridgeRoute(from, to, amount, cctp: true, ahead: left(from))
        case .intents(let from, let to, let amount): intentsRoute(from, to, amount, ahead: left(from))
        case .usdt(let from, let to, let amount, let layerZero): usdtRoute(command, from, to, amount, layerZero: layerZero)
        case .aaveBorrow(let x?, let net), .aaveCollateral(let x?, let net): aaveDebtRoute(command, x, net)
        case .aaveRepay(let x, let net): aaveDebtRoute(command, x, net)
        case .kaminoBorrow(let x?, let stock, let adding): kaminoDebtRoute(command, x, stock, adding)
        case .kaminoRepay(let x, _): kaminoDebtRoute(command, x, nil, nil)
        case .gas(let place, let usd): gasRoute(place, usd ?? 1)
        case .claimRewards, .sweepRewards: claimRoute()
        default: ends(command).map { from, to in
            let footer = if case .sellStock = command {
                "Two Robinhood Chain transactions: an exact approve and the Uniswap swap, which may only pay this wallet. Press Confirm. Cancel or “cancel” drops it."
            } else if case .buy(let a, _) = command, a.ondo {
                "One Solana signature, checked and simulated before it’s signed. " + Ondo.terms(russian: false) + " Press Confirm. Cancel or “cancel” drops it."
            } else {
                "One Solana signature, checked and simulated before it’s signed. Press Confirm. Cancel or “cancel” drops it."
            }
            // «Sell all USDT» reads as the amount its first step found held: «Sell 0.999604 USDT».
            // «all 0.034429 SPCX» (all, with its number) replaces it too: «all» alone never stands on a card.
            let held = from.title.hasPrefix("all") && !from.title.contains(where: \.isNumber) ? nil : from.title.split(separator: " ").last.map { "all \($0)" }
            let title = readable(command.summary.prefix(1).uppercased() + command.summary.dropFirst())
            return MoveRoute(title: held.map { title.replacingOccurrences(of: $0, with: from.title) } ?? title, footer: footer, steps: around(command, [from, to]))
        }
        }
    }

    /// «all» alone never stands on a card (the owner's rule): where the route's first step found the amount held, its
    /// title and any other step still saying «all X» say that amount too («Swap all SPCX → USDG on Robinhood» was the
    /// title over a card that had the number). «all available» stays as the small line under it.
    nonisolated static func withHeld(_ route: MoveRoute) -> MoveRoute {
        guard let from = route.steps.first, saysAmount(from.title), let symbol = from.title.split(separator: " ").last else { return route }
        var r = route
        // The ticker as the command wrote it («all CBBTC») for the one the wallet holds («cbBTC»).
        let bare = "all \(symbol)"
        r.title = r.title.replacingOccurrences(of: bare, with: from.title, options: .caseInsensitive)
        for i in r.steps.indices where r.steps[i].title.caseInsensitiveCompare(bare) == .orderedSame { r.steps[i].title = from.title }
        return r
    }

    /// Borrowing USDC on Kamino against a stock — put up first when the command brings it — or paying it back: the
    /// collateral, the loan with the health factor before and after (quoted while the card waits), where the USDC ends.
    func kaminoDebtRoute(_ command: WalletCommand, _ amount: Decimal?, _ stock: String?, _ adding: Decimal?) -> MoveRoute {
        let q = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        func line(_ way: String) -> String? { q?.first(where: { $0.way == way }).map(\.gets) }
        let what = amount.map { Fmt.num($0, maxFraction: 6) } ?? "all"
        let free = solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""
        if case .kaminoRepay = command {
            // «All» is what's owed, not all the wallet's USDC: the debt as quoted, a tenth of a percent over.
            let out = amount ?? q?.first { $0.way == "debt" }.map { ($0.worth * Decimal(string: "1.001")!).rounded(6, .up) }
            return MoveRoute(title: "Repay \(amount == nil ? out.map { "all ≈ \(Fmt.num($0, maxFraction: 6))" } ?? "all" : what) USDC on Kamino",
                             footer: "One transaction: the USDC goes back to Kamino against this wallet's own loan, never anyone else's, and Kamino takes no more than is owed. "
                                + "The collateral stays until you withdraw it. Press Confirm.",
                             steps: [step("usdc", "FROM · SOLANA", out.map { "\(amount == nil ? "all ≈ " : "")\(Fmt.num($0, maxFraction: 6)) USDC" } ?? "all owed · reading…", free, .solana,
                                          money: out.map { moneyMove("USDC", on: "solana", by: -$0) } ?? []),
                                     step("kamino", "REPAY · KAMINO", line("debt").map { "debt \($0)" } ?? "\(what) USDC",
                                          (line("market").map { "\($0) · " } ?? "") + "the debt goes down, the collateral stays", .kamino)])
        }
        let logo = stockLogo(stock)
        // SOL stands on Kamino's main market, a Backpack stock on its own one.
        let sol = stock == "SOL", position = kaminoPosition(stock)
        // What Kamino holds of the collateral and what the wallet owes there now, and after: the cards' was → after boxes.
        let up = position?.collateral.first { $0.symbol == stock }?.tokens ?? 0, owed = position?.debts.first { $0.symbol == "USDC" }?.tokens ?? 0
        var steps: [ActivityBubble] = []
        if let stock, let adding {
            steps.append(step(logo, "FROM · SOLANA", "\(Fmt.num(adding, maxFraction: 6)) \(stock)", "", .solana, money: moneyMove(stock, on: "solana", by: -adding)))
        }
        // On the main market every deposit is collateral: savings there (USDC) hold the loan too, and count in the total.
        let savings = sol && position?.collateral.contains { $0.symbol != "SOL" && $0.valueUSD > 0 } == true
        let held = stock == nil ? "what you put up on Kamino" : savings ? "Kamino Lend · your savings there count as collateral too"
            : sol ? "Kamino Lend · not sold" : "Backpack market · not sold"
        steps += [step(logo, "COLLATERAL · KAMINO", line("collateral") ?? "reading…", held, .kamino,
                       money: stock.map { vaultMove("Kamino", $0, was: up, by: adding ?? 0) } ?? []),
                  step("kamino", "BORROW · KAMINO", "\(what) USDC", line("health").map { "health factor \($0)" } ?? "health factor: reading…", .kamino,
                       money: vaultMove("Kamino debt", "USDC", was: owed, by: amount)),
                  step("usdc", "TO · SOLANA", "\(what) USDC", line("rate").map { "your wallet · \($0)" } ?? "your wallet", .solana,
                       money: amount.map { moneyMove("USDC", on: "solana", by: $0) } ?? [])]
        // A loan the executor would refuse says so on the card, with how much it would take.
        let health = q?.first { $0.way == "health" }?.worth, available = q?.first { $0.way == "available" }?.worth
        let rent = q?.first { $0.way == "rent" }?.worth, back = q?.first { $0.way == "rentBack" }?.worth
        let kept = Decimal(TopUpOrder.solanaFeeFloor) / 1_000_000_000
        let refused: String? = if let amount, let available, amount > available {
            "Kamino lends at most \(Fmt.usd(available)) against this collateral: ihatecrypto won't sign \(what) USDC. Borrow less, or put more up."
        } else if let health, health > 0, health < Executor.minimumHealth {
            "That leaves a health factor of \(Fmt.num(health, maxFraction: 2)), under ihatecrypto's 1.5: it won't sign this. Borrow less, or put more up."
        } else if sol, let adding, let have = solana?.sol, adding + (rent ?? 0) + kept > have {
            // SOL put up leaves the wallet its fees and the first deposit's rent: the move refuses what doesn't fit.
            "The wallet has \(Fmt.num(have, maxFraction: 4)) SOL: \(Fmt.num(adding, maxFraction: 6)) SOL put up" + (rent.map { ", ≈ \(Fmt.num($0, maxFraction: 4)) of Kamino's rent" } ?? "")
                + " and \(Fmt.num(kept, maxFraction: 3)) SOL for later fees don't all fit. Put up at most \(Fmt.num(max(0, have - (rent ?? 0) - kept).rounded(4, .down), maxFraction: 4)) SOL."
        } else { nil }
        // A first deposit opens the wallet's Kamino accounts: SOL's rent as simulated now, and what comes back.
        let rentWords = !sol ? " (the first time ≈ 0.023 SOL of rent, most of it back when all comes out)"
            : rent.map { r in " (the first time ≈ \(Fmt.num(r, maxFraction: 4)) SOL of rent and fee" + (back.map { ", ≈ \(Fmt.num($0, maxFraction: 4)) of it back when all comes out" } ?? "") + ")" }
            ?? (up > 0 ? "" : " (the first time's rent: reading…)")
        let first = stock.flatMap { s in adding.map { _ in "Two transactions: the \(s) goes in as collateral, then Kamino lends \(what) USDC against it, nothing sold\(rentWords). " } }
        return MoveRoute(title: "Borrow \(what) USDC on Kamino" + (stock.map { " against \($0)" } ?? ""),
                         footer: (first ?? "Kamino lends \(what) USDC against what's up there, nothing sold. ")
                            + "ihatecrypto stops at a health factor of 1.5. " + (stock != nil && !sol ? "Stock prices stand still while US markets are closed. " : "") + "Press Confirm.",
                         steps: steps,
                         warning: refused ?? line("liquidation").flatMap { $0.isEmpty ? nil : "Liquidation if \($0): Kamino sells your \(stock ?? "collateral") at a penalty. Keep an eye on it, or borrow less." })
    }

    func step(_ logo: String, _ label: String, _ title: String, _ line: String, _ fill: RouteFill, money: [MoneyMove] = [],
                      address: String? = nil) -> ActivityBubble {
        let money = money.isEmpty ? nil : money
        // «all USDT» reads as the amount itself, «all available» small under it: the user wants the number, not «all».
        if title.hasPrefix("all "), let (x, symbol) = heldForAll(String(title.dropFirst(4)), fill: fill, label: label) {
            let all = label.hasPrefix("APPROVE") || line.hasPrefix("all available") ? line : line.isEmpty ? "all available" : "all available · \(line)"
            return ActivityBubble(kind: "step", label: label, title: "\(Fmt.num(x, maxFraction: 8)) \(symbol)", lines: [all], logo: logo, fill: fill, money: money, address: address)
        }
        return ActivityBubble(kind: "step", label: label, title: title, lines: [line], logo: logo, fill: fill, money: money, address: address)
    }

    /// A balance a step changes, read now: `symbol` on `place` and what `delta` makes of it (nil delta: all of it
    /// leaves). Empty when the balance can't be read: a card shows no number rather than a guess.
    func moneyMove(_ symbol: String, on place: String, by delta: Decimal?, approx: Bool = false) -> [MoneyMove] {
        if place == "robinhood", ["USDC", "USDG"].contains(symbol.uppercased()), let usdg = robinhood?.usdg {
            return [MoneyMove(place: "Robinhood", symbol: "USDG", was: usdg, after: max(0, usdg + (delta ?? -usdg)), approx: approx)]
        }
        guard let (was, held) = heldForAll(symbol, fill: RouteFill(rawValue: place) ?? .check, label: "· " + WalletCommand.placeName(place).uppercased())
                ?? nativeHeld(symbol, on: place) else { return [] }
        return [MoneyMove(place: WalletCommand.placeName(place), symbol: held, was: was, after: max(0, was + (delta ?? -was)), approx: approx)]
    }

    /// A network's own coin as its balance holds it (ETH on Base and Robinhood Chain, the others' native token).
    func nativeHeld(_ symbol: String, on place: String) -> (Decimal, String)? {
        let coin = symbol.uppercased()
        guard coin == (EVMNetwork.named(place)?.gasCoin ?? "ETH") else { return nil }
        if place == "base", let eth = base?.eth { return (eth, coin) }
        if place == "robinhood", let eth = robinhood?.eth { return (eth, coin) }
        return (holdings + otherTokens).first { $0.chain == place && $0.native }.map { ($0.amount, coin) }
    }

    /// What's in a place the rates name («Kamino Lend», «Aave on Base», «Morpho · Arbitrum», «HLP») now; nil when it
    /// isn't read.
    func deposited(in place: String) -> Decimal? {
        let n = place.lowercased()
        if n.contains("kamino") { return kamino }
        if n.contains("jupiter") { return lent("USDC") }
        if n.contains("hlp") { return hlp.equity }
        for name in ["Aave", "Morpho"] where n.contains(name.lowercased()) {
            if n.contains("base") || !n.contains("·") && !n.contains(" on ") { return name == "Aave" ? base?.aave : base?.morpho }
            return lendingElsewhere.first { $0.place.lowercased() == n }?.usdc ?? 0
        }
        return nil
    }

    /// What «all» of a token is on a card's step, and its ticker as held: the place from the step's color, else from its
    /// label («FROM · POLYGON»), else the one place the wallet holds that ticker. nil when it can't be told.
    func heldForAll(_ symbol: String, fill: RouteFill, label: String = "") -> (Decimal, String)? {
        let want = symbol.uppercased()
        let place: String? = switch fill {
        case .solana, .jupiter, .kamino, .jito: "solana"
        case .hyperliquid, .hlp: "hyperliquid"
        case .base, .arbitrum, .robinhood, .near, .tempo, .hyperevm: fill.rawValue
        default: EVMNetwork.all.map(\.key).first { label.hasSuffix("· " + WalletCommand.placeName($0).uppercased()) }
        }
        // Robinhood Chain's dollar is USDG, whichever of the two the command wrote.
        if place == "robinhood", ["USDC", "USDG"].contains(want), let x = robinhood?.usdg { return (x, "USDG") }
        if want == "USDC", let place, let x = usdc(on: place) { return (x, "USDC") }
        if want == "SOL", place == "solana", let x = solana?.sol { return (x, "SOL") }
        // Robinhood's stock tokens are kept apart from the other holdings: «swap all SPCX → USDG on Robinhood» found
        // nothing held, so its cards and title said a bare «all SPCX».
        return Self.held(want, place: place, among: Self.heldTokens(holdings + (solana?.tokens ?? []), stocks: robinhood?.stocks ?? []))
    }

    /// What a move between two places has besides its ends: a stock token sold on Robinhood Chain is approved exactly
    /// first, and HLP keeps a deposit for 4 days.
    func around(_ command: WalletCommand, _ ends: [ActivityBubble]) -> [ActivityBubble] {
        switch command {
        case .sellStock(let s, let x):
            let name = s.hasPrefix("0x") ? (favoriteToken(s)?.symbol ?? tokenLabel(s)) : s.uppercased()
            return [approve(x.map { "\(Fmt.num($0, maxFraction: 6)) \(name)" } ?? "all \(name)", for: "Uniswap", logo: "uni", .robinhood)] + ends
        case .hlp(true, _):
            let out = Calendar.current.date(byAdding: .day, value: 4, to: Date()) ?? Date()
            return ends + [step("hype", "LOCKED · 4 DAYS", ends.last?.title ?? "USDC", "HLP lets it out from \(Fmt.date(out))", .hlp)]
        default:
            return ends
        }
    }

    /// The way the card showed for the move (Executor.holdsShownWay): the one picked on the route's step as quoted, else
    /// the best one; nil while unquoted.
    func shownWay(_ c: WalletCommand, prefer: String?) -> String? {
        guard let ways = swapQuote.flatMap({ $0.command == c ? $0.ways : nil }) else { return nil }
        guard let prefer else { return ways.first?.way }
        return ways.first { $0.way == prefer || $0.way.hasPrefix(prefer + ":") }?.way
    }

    func bestWay(_ ways: [(way: String, gets: String, worth: Decimal)]?) -> ActivityBubble {
        guard let ways else { return step("relay", "RELAY OR BRIDGE · COMPARING", "comparing…", "Relay swap vs Relay + Uniswap or KyberSwap", .relay) }
        guard let best = ways.first else { return step("relay", "RELAY OR BRIDGE · COMPARING", "no quote now", "asking again every 30 s", .relay) }
        let other = ways.dropFirst().first.map { Self.wayName($0.way) } ?? (best.way == "relay" ? "Relay + an exchange" : "Relay swap")
        let margin = ways.dropFirst().first.map { best.worth - $0.worth }
        let line = switch margin {
        case nil: "\(other) doesn't quote it now"
        case let m? where m < Decimal(string: "0.01")!: "about the same as \(other)"
        case let m?: "\(Fmt.usd(m)) more than \(other)"
        }
        // The bridge's way says «RELAY + KYBERSWAP» alone: with «· BEST NOW» after it the name was cut («RELAY + UNISW…»),
        // and its line says it leaves more. It starts with RELAY: that's what makes it the step whose way can be picked.
        let bridged = best.way.hasPrefix("bridge:")
        return step("relay", "\(Self.wayName(best.way).uppercased())\(bridged ? "" : " · BEST NOW")", "≈ \(best.gets)", line, .relay)
    }

    /// A swap's price while its card waits for Confirm: quoted once (both ways of a Base or Arbitrum trade, the better
    /// first), and again on Refresh — Confirm holds `quoteLife` after a quote (quoteState). Nothing is signed; the executor
    /// quotes once more right before signing. A quote that fails is asked again every 15 s.
    func quoteSwap(_ command: WalletCommand) async {
        pricedCommand = nil
        let (place, token, usdc, sell): (String, String, Decimal?, Decimal?)
        switch command {
        case .buyOn(let p, let t, let u?, _): (place, token, usdc, sell) = (p, t, u, nil)
        case .sellOn(let p, let t, let a, _): (place, token, usdc, sell) = (p, t, nil, a)
        case .buyStock(let s, let u?): await quoteStock(command, s, usdc: u, sell: nil); return
        case .sellStock(let s, let a): await quoteStock(command, s, usdc: nil, sell: a); return
        // Solana through Jupiter, Hyperliquid's spot book at its mids: the other two «token for token» places.
        case .swapOn("solana", let a, let b, let x?):
            if let from = await solanaAsset(a, note: nil, quiet: true), let to = await solanaAsset(b, note: nil, quiet: true) {
                await quoteJupiter(command, from: from, to: to, amount: x)
            }
            return
        case .swapOn("near", let a, let b, let x?):
            await quoteCross(command, a, "near", b, "near", x)
            return
        case .swapOn("hyperliquid", let a, let b, let x?):
            while !Task.isCancelled {
                if let gets = try? await Executor.spotSwapQuote(from: a, to: b, amount: x) {
                    guard !Task.isCancelled else { return }
                    swapQuote = (command, [("Hyperliquid", gets, 0)])
                    return
                }
                try? await Task.sleep(for: .seconds(15))
            }
            return
        case .swapOn(let p, let a, let b, let x): await quotePair(command, p, a, b, x); return
        case .crossSwap(let a, let from, let b, let to, let x): await quoteCross(command, a, from, b, to, x); return
        case .swapPrivately(let a, let from, let b, let to, let x): await quotePrivateSwap(command, a, from, b, to, x); return
        case .limitOrder(let sell, let coin, let on, let price, let x, let usdcOn, _): await quoteLimit(command, sell, coin, on, price, x, usdcOn); return
        case .jupiterLimit(let sell, let a, let price, let x, _): await quoteJupiterLimit(command, sell, a, price, x); return
        // A move between networks: what each bridge lands, costs and takes, the one it goes by first. Not a priced swap:
        // Confirm doesn't wait for it, and the executor asks them all again before signing.
        case .usdt(let from, let to, let x, let layerZero):
            if let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) { await quoteBridges(command) { try await $0.usdtWays(from: a, to: b, usdt: x, layerZero: layerZero) } }
            return
        case .bridge(let from, let to, let x):
            if let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) { await quoteBridges(command) { try await $0.bridgeWays(from: a, to: b, usdc: x) } }
            return
        // Solana through Jupiter: what the buy gets, or the sale leaves.
        case .buy(let asset, let u?): await quoteJupiter(command, from: .usdc, to: asset, amount: u); return
        case .sell(let asset, let a?): await quoteJupiter(command, from: asset, to: .usdc, amount: a); return
        // Hyperliquid's spot book at its mid: an estimate for the card, the order keeps within 1% of it.
        case .hlSpotBuy(let s, let u?): await quoteSpot(command, s, usdc: u, sell: nil); return
        case .hlSpotSell(let s, let x?): await quoteSpot(command, s, usdc: nil, sell: x); return
        case .aaveBorrow(let x?, let net):
            // The health factor after the borrow and the price of ETH that would liquidate it, read again every 30 s.
            guard let wallet = previewWallet, let m = AaveV3.markets.first(where: { $0.chain == net }) else { return }
            while !Task.isCancelled {
                let p = try? await executor(wallet).aaveBorrowPreview(m, usdc: x)
                guard !Task.isCancelled else { return }
                if let p {
                    let now = p.now.health.map { Fmt.num($0, maxFraction: 2) } ?? "∞", after = p.after.map { Fmt.num($0, maxFraction: 2) } ?? "∞"
                    swapQuote = (command, [("health", "\(now) → \(after)", p.after ?? 0), ("liquidation", p.liquidation.map { "ETH ≤ \(Fmt.usd($0))" } ?? "", 0),
                                           ("collateral", Fmt.usd(p.now.collateral), p.now.collateral)])
                }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        case .kaminoBorrow(let x?, let stock, let adding):
            // The health factor after the borrow, the stock's price that would liquidate it and the rate, every 30 s.
            guard let wallet = previewWallet else { return }
            while !Task.isCancelled {
                let p = try? await executor(wallet).kaminoBorrowPreview(usdc: x, against: stock, adding: adding)
                guard !Task.isCancelled else { return }
                if let p {
                    let now = p.healthNow.map { Fmt.num($0, maxFraction: 2) } ?? "∞", after = p.healthAfter.map { Fmt.num($0, maxFraction: 2) } ?? "∞"
                    swapQuote = (command, [("health", "\(now) → \(after)", p.healthAfter ?? 0),
                                           ("liquidation", p.liquidationPrice.map { "\(p.stock ?? "the collateral") ≤ \(Fmt.usd($0))" } ?? "", 0),
                                           ("collateral", p.stock.map { "\(Fmt.num(p.stockTokens, maxFraction: 6)) \($0) · \(Fmt.usd(p.collateralUSD))" } ?? Fmt.usd(p.collateralUSD), p.collateralUSD),
                                           ("rate", "\(Fmt.num(p.borrowAPY.rounded(2, .plain)))% a year", p.borrowAPY),
                                           ("available", Fmt.usd(p.availableUSD), p.availableUSD)]
                                          + (p.firstRentSOL.map { [("rent", "≈ \(Fmt.num($0, maxFraction: 4)) SOL", $0)] } ?? [])
                                          + (p.rentBackSOL.map { [("rentBack", "≈ \(Fmt.num($0, maxFraction: 4)) SOL", $0)] } ?? []))
                }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        case .aaveRepay(nil, let net):
            // «Repay all»: the debt now, for the card's number.
            guard let wallet = previewWallet, let m = AaveV3.markets.first(where: { $0.chain == net }),
                  let a = try? await executor(wallet).aaveAccount(m), !Task.isCancelled else { return }
            swapQuote = (command, [("debt", Fmt.usd(a.debt), a.debt)])
            return
        case .kaminoRepay(_, let against):
            // What is owed now, on the market that holds the loan.
            let owner = solanaAddress
            for m in Kamino.markets(against: against) {
                if let loan = try? await Kamino.loan(wallet: owner, market: m), loan.debtUSD > 0 {
                    guard !Task.isCancelled else { return }
                    swapQuote = (command, [("debt", Fmt.usd(loan.debtUSD), loan.debtUSD),
                                           ("market", m == Kamino.backpackMarket ? "Backpack market" : "main market", 0)])
                    return
                }
            }
            return
        case .sendToken(let name, let token, let x?, let network):
            if let r = try? acrossRecipient(name, token: token, network: network) { await quoteAcross(command, r.symbol, x, r.entry.network.rawValue, r.address) }
            return
        case .sendPrivately(let name, let token, let x, let network):
            if let r = try? privateRecipient(name, token: token, network: network) { await quoteAcross(command, r.symbol, x, r.network, r.address, confidential: true) }
            return
        case .intents(let from, let to, let x):
            // What lands, every 30 s while the card waits: the executor holds the move to it (within 1%).
            guard let wallet = previewWallet, let amount = x ?? (from == "solana" ? solana?.usdc : self.usdc(on: from)), amount > 0 else { return }
            while !Task.isCancelled {
                let q = await executor(wallet).intentsQuote(from: from, to: to, usdc: amount)
                guard !Task.isCancelled else { return }
                if let q { swapQuote = (command, [("arrives", "\(Fmt.num(q.out, maxFraction: 4)) USDC on \(WalletCommand.placeName(to))" + (q.seconds.map { " · ≈ \($0) s" } ?? ""), q.out)]) }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        default: return
        }
        var from: String?, keep = false
        if case .buyOn(_, _, _, let f) = command { from = f }
        if case .sellOn(_, _, _, let k) = command { keep = k }
        guard let wallet = previewWallet, let net = EVMNetwork.named(place) else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let ways = try? await executor(wallet).swapQuotes(net, token, usdc: usdc, sell: sell, from: from, keep: keep)
            guard !Task.isCancelled else { return }
            // A failed quote keeps the last good one.
            if let ways, !ways.isEmpty { swapQuote = (command, ways); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A Solana buy or sale through Jupiter: its quote for the amount said.
    func quoteSpot(_ command: WalletCommand, _ symbol: String, usdc: Decimal?, sell: Decimal?) async {
        while !Task.isCancelled {
            if let gets = try? await Executor.spotQuote(symbol, usdc: usdc, sell: sell) {
                guard !Task.isCancelled else { return }
                swapQuote = (command, [("Hyperliquid", gets, 0)])
                return
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// Where Confirm stands on a priced swap waiting for it: still quoting, fresh for so many seconds, or stale (Refresh).
    /// `none`: not a priced swap, Confirm as always.
    func quoteState(at now: Date) -> QuoteState {
        guard case .wallet(let c)? = pendingAction, pricedCommand == c else { return .none }
        guard let q = swapQuote, q.command == c else { return .quoting }
        guard !q.ways.isEmpty else { return .stale }
        guard let at = swapQuotedAt else { return .quoting }
        let left = Self.quoteLife - now.timeIntervalSince(at)
        return left > 0 ? .fresh(seconds: Int(left.rounded(.up))) : .stale
    }

    /// What the swap waiting for Confirm gets and at what rate, from its quote: «You get ≈ 23.01 SPX · 1 SPX ≈ $0.4346».
    func swapLine(_ c: WalletCommand) -> String? {
        guard let q = swapQuote, q.command == c, let best = q.ways.first else { return nil }
        if case .sendToken = c { return best.gets }   // a coin bought on the way: its cost in USDC, the fees, the time
        if case .sendPrivately = c { return best.gets }
        if case .limitOrder = c { return best.gets }   // it rests: nothing is got now, the market is the line
        if case .jupiterLimit = c { return best.gets }
        // A loan's card is quoted with its health and debt, not with a coin it gets: «You get ≈ ∞ → 3.82» was the health.
        switch c {
        case .kaminoBorrow, .aaveBorrow, .aaveCollateral:
            if let h = q.ways.first(where: { $0.way == "health" }) { return "Health factor \(h.gets)" }
        case .kaminoRepay, .aaveRepay:
            if let d = q.ways.first(where: { $0.way == "debt" }) { return "Owed \(d.gets)" }
        default: break
        }
        guard let m = best.gets.firstMatch(of: /([\d,]+(?:\.\d+)?)\s+([^\s·≈(]+)/),
              let out = Decimal(string: String(m.1).replacingOccurrences(of: ",", with: "")), out > 0 else { return "You get ≈ \(best.gets)" }
        let got = String(m.2)
        let pays: (amount: Decimal, symbol: String)? = switch c {
        case .buy(_, let u?), .buyOn(_, _, let u?, _), .buyStock(_, let u?): (u, "USDC")
        case .sell(let a, let x?): (x, a.symbol)
        case .sellOn(_, let t, let x?, _): (x, tokenSymbol(t) ?? (t.hasPrefix("0x") ? "\(t.prefix(6))…" : t))
        case .sellStock(let s, let x?): (x, s)
        case .swapOn(_, let a, _, let x?), .crossSwap(let a, _, _, _, let x?), .swapPrivately(let a, _, _, _, let x): (x, a)
        default: nil
        }
        var line = "You get ≈ \(Fmt.num(out, maxFraction: 6)) \(got)"
        if let pays, pays.amount > 0 {
            let dollars = Stablecoins.dollars
            if dollars.contains(pays.symbol.uppercased()) { line += " · 1 \(got) ≈ $\(Fmt.price(pays.amount / out))" }
            else if dollars.contains(got.uppercased()) { line += " · 1 \(pays.symbol) ≈ $\(Fmt.price(out / pays.amount))" }
            else { line += " · 1 \(pays.symbol) ≈ \(Fmt.price(out / pays.amount)) \(got)" }
            // Dollars in, and what arrives valued in dollars (the way's worth, or a cross-network quote's «≈ $X»).
            let worth = best.worth > 0 ? best.worth
                : best.gets.firstMatch(of: /≈\s*\$([\d,]+(?:\.\d+)?)/).flatMap { Decimal(string: String($0.1).replacingOccurrences(of: ",", with: "")) }
            if dollars.contains(pays.symbol.uppercased()), let worth, let warning = Fmt.feeWarning(paid: pays.amount, worth: worth) { line += " · " + warning }
        }
        return line
    }

    /// A token-for-token swap: Uniswap's best route quoted while the card waits, again every 30 s; nothing is signed.
    func quotePair(_ command: WalletCommand, _ place: String, _ from: String, _ to: String, _ amount: Decimal?) async {
        guard let wallet = previewWallet, let net = EVMNetwork.named(place) else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).pairQuote(net, from: from, to: to, amount: amount)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A coin to an address on a network only NEAR Intents reaches: what it costs in USDC and where that comes from, again
    /// every 30 s.
    func quoteAcross(_ command: WalletCommand, _ symbol: String, _ amount: Decimal, _ network: String, _ address: String,
                             confidential: Bool = false) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).acrossQuote(symbol, amount: amount, network: network, to: address, confidential: confidential)
            guard !Task.isCancelled else { return }
            if let q {
                // What it's worth there, and what 1Click and the network keep: a small BTC send loses a fifth to fees.
                let cost = Decimal(string: q.quote.amountInFormatted) ?? 0, worth = q.quote.amountOutUSD
                let fees = worth.map { cost - $0 }.map { $0 > 0 ? " · fees ≈ \(Fmt.usd($0)) (\(Fmt.num($0 / cost * 100, maxFraction: 0))%)" : "" } ?? ""
                let time = q.quote.timeEstimate.map { $0 >= 120 ? " · ≈ \($0 / 60) min" : " · ≈ \($0) s" } ?? ""
                acrossReceipt = (command, symbol.uppercased(), network, cost, q.source?.name ?? "Solana", worth, q.quote.timeEstimate)
                swapQuote = (command, [(q.source?.name ?? "Solana", "≈ \(Fmt.num(cost)) USDC for \(worth.map(Fmt.usd) ?? "?") of it\(fees)\(time)", 0)])
                return
            }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A private swap: Confidential Intents' quote, asked again until it answers.
    func quotePrivateSwap(_ command: WalletCommand, _ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).intentQuoteText(a, on: from, for: b, on: to, amount: amount, near: nearAddress, confidential: true)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A limit order's market: what 1Click gives for this size now, again every 30 s while the card waits — the order rests
    /// at its own price, so Confirm doesn't wait for it, and the executor asks again and refuses a price through the market.
    func quoteLimit(_ command: WalletCommand, _ sell: Bool, _ coin: String, _ on: String, _ price: Decimal, _ amount: Decimal, _ usdcOn: String) async {
        guard let wallet = previewWallet else { return }
        while !Task.isCancelled {
            if let plan = try? await executor(wallet).limitOrderText(sell: sell, coin: coin, on: on, price: price, amount: amount, usdcOn: usdcOn, near: nearAddress),
               let market = plan.market {
                guard !Task.isCancelled else { return }
                let atOnce = Executor.limitFillsAtOnce(sell: sell, price: price, market: market)
                let gap = (price - market) / market * 100
                swapQuote = (command, [("1Click", "\(coin) ≈ \(Fmt.usd(market)) now" + (atOnce ? " · fills at once: that's a swap" : " · \(gap > 0 ? "+" : "")\(Fmt.num(gap, maxFraction: 1))% away"), 0)])
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// A Jupiter limit order's market: what Jupiter gives for this size now, again every 30 s while the card waits.
    func quoteJupiterLimit(_ command: WalletCommand, _ sell: Bool, _ asset: SpotAsset, _ price: Decimal, _ amount: Decimal) async {
        guard let wallet = previewWallet else { return }
        while !Task.isCancelled {
            if let plan = try? await executor(wallet).jupiterLimitPlan(sell: sell, asset: asset, price: price, amount: amount), let market = plan.market {
                guard !Task.isCancelled else { return }
                let atOnce = Executor.limitFillsAtOnce(sell: sell, price: price, market: market)
                let gap = (price - market) / market * 100
                swapQuote = (command, [("Jupiter", "\(asset.symbol) ≈ \(Fmt.usd(market)) now" + (atOnce ? " · fills at once: that's a swap" : " · \(gap > 0 ? "+" : "")\(Fmt.num(gap, maxFraction: 1))% away"), 0)])
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// A swap between networks: Relay's quote, again every 30 s.
    func quoteCross(_ command: WalletCommand, _ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal?) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).crossQuoteText(a, on: from, for: b, on: to, amount: amount, near: nearAddress)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// The bridges of a move between networks as they quote it now (Executor.usdtWays, bridgeWays); asked again every
    /// 15 s until they answer.
    func quoteBridges(_ command: WalletCommand, _ ways: (Executor) async throws -> [BridgeWay]) async {
        guard let wallet = previewWallet else { return }
        while !Task.isCancelled {
            let quoted = try? await ways(executor(wallet))
            guard !Task.isCancelled else { return }
            if let quoted, !quoted.isEmpty { swapQuote = (command, quoted); return }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A Robinhood Chain buy or sale: Uniswap v4, v3 and Relay's swap quoted, again every 30 s, the best first.
    func quoteStock(_ command: WalletCommand, _ symbol: String, usdc: Decimal?, sell: Decimal?) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let ways = try? await executor(wallet).stockQuotes(symbol, usdc: usdc, sell: sell)
            guard !Task.isCancelled else { return }
            if let ways, !ways.isEmpty { swapQuote = (command, ways); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// What a deposit or a buy spends and where, and how much of it that place lacks; nil when it has it, or the move
    /// brings its own money (a source the user named).
    func fundingNeed(_ c: WalletCommand) -> (short: Decimal, net: String)? {
        let amount: Decimal, net: String
        switch c {
        case .aave(true, let a?, let n), .morpho(true, let a?, let n), .buyOn(let n, _, let a?, nil): (amount, net) = (a, n)
        case .buyStock(_, let a?): (amount, net) = (a, "robinhood")
        case .lendDeposit("USDC", let a?), .kamino(true, "USDC", let a?), .buy(_, let a?), .jupiterDCA(_, let a?, _, _): (amount, net) = (a, "solana")
        default: return nil
        }
        let short = amount - (usdc(on: net) ?? 0)
        return short > 0 ? (short, net) : nil
    }

    /// `intents`: every leg through NEAR Intents (a loan guard's top-up).
    func fundingLegs(_ short: Decimal, _ net: String, intents: Bool = false) -> [String]? {
        let evm = EVMNetwork.searched.map { FundingPlan.Place(key: $0.key, name: $0.name, usdc: usdc(on: $0.key) ?? 0) }
        return FundingPlan.legs(short: short, target: net, targetName: WalletCommand.placeName(net), solana: solana?.usdc ?? 0, evm: evm,
                                hyperliquid: hl?.withdrawable ?? 0, near: near, nearPrice: markets["NEAR"]?.markPx,
                                intents: intents ? Set(["base", "arbitrum", "ethereum"]) : nil)   // OneClick.Asset.usdc(onEVM:)
    }

    /// «All there is»: the same move for what the place holds, when that's worth a move.
    func allThere(_ c: WalletCommand, have: Decimal, unit: String, recommended: Bool) -> [ChatRouter.Option] {
        let amount = unit == "USDC" ? have.rounded(2, .down) : have
        guard amount > 0, unit != "USDC" || amount >= Decimal(string: "0.5")! else { return [] }
        let all = c.with(amount: amount)
        guard all != c else { return [] }
        return [ChatRouter.Option(title: say("All there is: \(Fmt.num(amount, maxFraction: 6)) \(unit)", "Всё, что есть: \(Fmt.num(amount, maxFraction: 6)) \(unit)"),
                                  comment: all.summary, command: all.summary, recommended: recommended)]
    }

    /// `ahead`: for a step of a chain that moves the network's own idle dollars, what the steps before it leave of them.
    func backRoute(from place: String, amount: Decimal?, network: String = "base", ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        if network != "base" {
            let name = WalletCommand.placeName(network), lending = place == "aave" || place == "morpho"
            let what = place == "aave" ? "Aave" : "Morpho"
            let held = lending ? nil : usdc(on: network).map { max(0, $0 + ahead.by) }
            let lent = lending ? lentElsewhere(what, on: network) : 0
            let (x, mark) = lending ? (amount ?? (lent > 0 ? lent : nil), "") : Self.movingAtTurn(amount, held: usdc(on: network), ahead: ahead)
            let moving = x.map { mark + Fmt.num($0) } ?? "all"
            let from = lending
                ? step(place, "FROM · \(what.uppercased()) ON \(name.uppercased())", "\(moving) USDC", "with the interest", place == "aave" ? .aave : .morpho,
                       money: vaultMove(what, "USDC", was: lent, by: x.map { -$0 }))
                : step(ModuleNetwork(place: network)?.logo ?? "eth", "FROM · \(name.uppercased())", "\(moving) USDC",
                       held.map { "free there: \(Fmt.num($0)) USDC" } ?? "free USDC", RouteFill(rawValue: network) ?? .relay,
                       money: moneyMove("USDC", on: network, by: x.map { -$0 }))
            return MoveRoute(title: lending ? "\(what) · withdraw \(moving) USDC on \(name) to Solana" : "\(name) · \(moving) USDC to Solana",
                             footer: (lending ? "Three \(name) transactions: withdraw from \(what), an exact approve and Relay’s deposit"
                                              : "Two \(name) transactions: an exact approve and Relay’s deposit")
                                + " — checked field by field before signing. Press Confirm.", steps: [
                from,
                approve("\(moving) USDC", for: "Relay", logo: "relay", .relay),
                step("relay", "BRIDGE · RELAY", "\(moving) USDC", "a few seconds", .relay),
                step("sol", "TO · SOLANA", "\(Self.landsMark(mark))\(x.map { Fmt.num($0) } ?? "all") USDC", "your own address ✓", .solana, money: x.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
            ])
        }
        // A network's own idle dollars are what the steps before leave of them; a deposit is what it is.
        let idle = place != "aave" && place != "morpho"
        let free = place == "arbitrum" ? arbitrumUSDC : place == "robinhood" ? robinhood?.usdg : base?.usdc
        let available = idle ? free.map { max(0, $0 + ahead.by) } : place == "aave" ? base?.aave : base?.morpho
        // «≈» or «≥» before a figure the steps before make: «all» of it, or an amount they don't cover.
        let (moving, est) = idle ? Self.movingAtTurn(amount, held: free, ahead: ahead) : (amount.map { min($0, available ?? $0) } ?? available, "")
        let chainName = place == "arbitrum" ? "Arbitrum" : place == "robinhood" ? "Robinhood Chain" : "Base"
        // What leaves: the amount moved, the place's balance now → after in the money box.
        let stable = place == "robinhood" ? "USDG" : "USDC"
        let leaves = available.flatMap { a in moving.map { [MoneyMove(place: place == "aave" ? "Aave" : place == "morpho" ? "Morpho" : chainName, symbol: stable, was: a, after: max(0, a - $0))] } } ?? []
        let from = place == "morpho"
            ? step("morpho", "FROM · MORPHO ON BASE", moving.map { "\(Fmt.num($0)) USDC" } ?? "—",
                   morphoAPY.map { "earning ≈ \(Fmt.num($0))% until now" } ?? "with the interest", .morpho, money: leaves)
            : place == "aave"
            ? step("aave", "FROM · AAVE ON BASE", moving.map { "\(Fmt.num($0)) USDC" } ?? "—",
                   aaveAPY.map { "earning ≈ \(Fmt.num($0.rounded(2, .plain)))% until now" } ?? "with the interest", .aave, money: leaves)
            : step(place == "arbitrum" ? "arb" : place == "robinhood" ? "robinhood" : "base", "FROM · \(chainName.uppercased())",
                   moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "—",
                   "idle \(stable)", place == "arbitrum" ? .arbitrum : place == "robinhood" ? .robinhood : .base, money: leaves)
        return MoveRoute(title: place == "aave" || place == "morpho" ? "\(place == "aave" ? "Aave" : "Morpho") · withdraw \(moving.map { Fmt.num($0) } ?? "all") USDC to Solana" : "\(chainName) · \(moving.map { est + Fmt.num($0) } ?? "all") USDC to Solana",
                         footer: (place == "aave" || place == "morpho" ? "Three Base transactions: withdraw from \(place == "aave" ? "Aave" : "Morpho"), an exact approve and Relay’s deposit" : "Two \(chainName) transactions: an exact approve and Relay’s deposit")
                            + " — checked field by field before signing. Press Confirm.", steps: [
            from,
            approve(moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "all of it", for: "Relay", logo: "relay", .relay),
            step("relay", "BRIDGE · RELAY", moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "—", "≈ $0.02 · a few seconds", .relay),
            step("sol", "TO · SOLANA", moving.map { "\(Self.landsMark(est))\(Fmt.num($0)) USDC" } ?? "—",
                 "your own address ✓", .solana, money: moving.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
        ])
    }
}

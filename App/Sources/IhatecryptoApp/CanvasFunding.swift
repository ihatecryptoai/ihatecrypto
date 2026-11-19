import DeFiKamino
import EVMChain
import Foundation
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import SwiftUI
import TradeExecution
import WalletCore

// Where a move's money is and how more gets there: holdings by place, the bridges, gas and top-ups that bring it.
extension Workspace {
    /// What the wallet holds of a token at a place, as last read; nil when not known (a balance that isn't read here).
    func held(_ symbol: String, on net: String) -> Decimal? {
        let s = symbol.uppercased()
        if s == "USDC" { return usdc(on: net) }
        switch (net, s) {
        case ("solana", "SOL"): return solana?.sol
        case ("base", "ETH"): return base?.eth
        case ("robinhood", "ETH"): return robinhood?.eth
        // Solana's read lists every token held: one missing from it is none.
        case ("solana", _) where solana != nil: return solana?.tokens.first { $0.symbol.uppercased() == s || $0.contract == symbol }?.amount ?? 0
        default: return holdings.first { $0.chain == net && ($0.symbol.uppercased() == s || $0.contract.lowercased() == symbol.lowercased()) }?.amount
        }
    }

    /// All the wallet's free money together can't pay the move: said before a card that would fail.
    func fundingShortfall(_ c: WalletCommand) -> String? {
        guard let (short, net) = fundingNeed(c), !oneSource(short, net), fundingLegs(short, net) == nil else { return nil }
        var free: [(String, Decimal)] = [("Solana", solana?.usdc ?? 0)]
        free += EVMNetwork.searched.compactMap { n in usdc(on: n.key).flatMap { $0 > 0 ? (n.name, $0) : nil } }
        free.append(("Hyperliquid", hl?.withdrawable ?? 0))
        if let price = markets["NEAR"]?.markPx, near > 0 { free.append(("NEAR", near * price)) }
        let listed = free.filter { $0.1 >= Decimal(string: "0.01")! }.map { "\($0.0) \(Fmt.usd($0.1))" }.joined(separator: ", ")
        return say("This needs \(Fmt.num(short)) USDC more on \(WalletCommand.placeName(net)), and all the free money together isn't enough: \(listed). Top up, or say a smaller amount.",
                   "Нужно ещё \(Fmt.num(short)) USDC на \(WalletCommand.placeName(net)), а всех свободных денег не хватает: \(listed). Пополни или назови сумму меньше.")
    }

    /// USDC free at a place: Solana, Hyperliquid's withdrawable, each EVM network (Ethereum and Polygon from the tokens read).
    func usdc(on place: String) -> Decimal? {
        switch place {
        case "solana": solana?.usdc
        case "base": base?.usdc
        case "ethereum": heldUSDC("ethereum", EVMRPC.ethereumUSDC)
        case "polygon": heldUSDC("polygon", EVMRPC.polygonUSDC)
        case "arbitrum": arbitrumUSDC
        case "robinhood": robinhood?.usdg
        case "tempo": tempoUSDC
        case "hyperevm": hyperevmUSDC
        case "optimism": optimismUSDC
        case "bnb": bnbUSDC
        case "hyperliquid": hl?.withdrawable
        default: nil
        }
    }

    /// USDC read with the other networks' tokens; nil until they've been read.
    /// The USDT on one of USDT0's networks, for a move's card and its «none there»: what the node said before the card
    /// (`freshenSource`, kept 5 min), else the portfolio's. A wallet holding no token at all has no portfolio row to go
    /// by: its card for 5 USDT was drawn with none to move (found on the development copy's new wallet, 2026-10-13).
    func heldUSDT(_ chain: String) -> Decimal? {
        if let r = usdtRead, r.place == chain, Date().timeIntervalSince(r.at) < 300 { return r.amount }
        return EVMNetwork.named(chain).flatMap { USDT0.on($0.rpc.chainId) }.flatMap { heldUSDC(chain, $0.token) }
    }

    func heldUSDC(_ chain: String, _ contract: String) -> Decimal? {
        otherTokens.first { $0.chain == chain && $0.contract == contract }?.amount ?? (otherTokens.isEmpty ? nil : 0)
    }

    /// Gas for a network: Solana's USDC → Relay → the network's own coin at our address (half a dollar of USDC comes along).
    func gasRoute(_ place: String, _ usd: Decimal) -> MoveRoute {
        // The network's own coin: HYPE on HyperEVM, POL on Polygon (the card said «ETH» on HyperEVM).
        let name = WalletCommand.placeName(place), coin = EVMNetwork.named(place)?.gasCoin ?? (place == "polygon" ? "POL" : "ETH")
        let fill: RouteFill = ["base": .base, "arbitrum": .arbitrum, "robinhood": .robinhood][place] ?? .relay
        return MoveRoute(title: "Gas · \(Fmt.usd(usd)) of \(coin) on \(name)",
                         footer: "One Solana signature for the Relay bridge: \(Fmt.usd(usd)) of \(coin) and half a dollar of USDC arrive at your own address on \(name). "
                            + "When Solana is short, Relay swaps \(name)'s own USDC for it there. Press Confirm.",
                         steps: [
            step("sol", "FROM · SOLANA", "\(Fmt.num(usd + Decimal(string: "0.58")!)) USDC", solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? "", .solana,
                 money: moneyMove("USDC", on: "solana", by: -(usd + Decimal(string: "0.58")!))),
            step("relay", "BRIDGE · RELAY", "\(Fmt.usd(usd)) of \(coin)", "+ 0.5 USDC along · a few seconds", .relay),
            step(ModuleNetwork(place: place)?.logo ?? "eth", "GAS · \(name.uppercased())", "≈ \(Fmt.usd(usd)) of \(coin)", "for the fees of the next moves there", fill,
                 money: markets[coin].flatMap { $0.markPx > 0 ? moneyMove(coin, on: place, by: usd / $0.markPx, approx: true) : nil } ?? []),
        ])
    }

    /// One EVM network → Relay → another, both our own address: no stop on Solana.
    /// `cctp`: through Circle's CCTP as asked, whatever Relay would land.
    /// `ahead`: for a step of a chain, what the steps before it add to the dollars on `from` (or take off them): «all»
    /// is then what will be there at its turn, said with «≈».
    func bridgeRoute(_ from: String, _ to: String, _ amount: Decimal?, cctp: Bool = false, ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to), stable = to == "robinhood" ? "USDG" : "USDC"
        let quoted = cctp ? nil : swapQuote.flatMap { $0.command == .bridge(from: from, to: to, amount) ? $0.ways : nil }
        // Marked when the figure is what the steps before leave: «all» of it, or an amount they don't cover.
        let (moving, mark) = Self.movingAtTurn(amount, held: usdc(on: from), ahead: ahead)
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        let shown = moving.map { mark + Fmt.num($0) } ?? "all"
        return MoveRoute(title: "Move \(shown) USDC · \(a) → \(b)",
                         footer: (cctp ? "Circle's CCTP: an exact approve and the burn on \(a) (one transaction where it batches). Circle mints on \(b) itself, "
                                       + "fast-transfer fee plus its gas, a minute or so. "
                                       : "An exact approve and the bridge's deposit on \(a), checked field by field before signing: Relay, unless NEAR Intents' 1Click "
                                       + "or Circle's CCTP lands more right then. ")
                            + "It pays only your own address on \(b). Press Confirm.",
                         steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDC", "USDC on \(a)", fill(from),
                 money: moneyMove("USDC", on: from, by: moving.map { -$0 })),
            cctp ? step("usdc", "BURN & MINT · CIRCLE'S CCTP", "\(shown) USDC", "≈ 1.3 bp + ≈ $0.08 of gas · Circle mints there", .relay)
                 : bridgeStep(quoted, title: "\(shown) USDC", fallback: ("relay", "BRIDGE · RELAY", "≈ $0.03 · a few seconds · no stop on Solana")),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", bridgeLands(quoted) ?? "\(Self.landsMark(mark))\(moving.map { Fmt.num($0) } ?? "all") \(stable)", "your own address ✓", fill(to),
                 money: moving.map { moneyMove(stable, on: to, by: $0, approx: true) } ?? []),
        ])
    }

    /// «move N USDC from A to B via NEAR Intents»: 1Click's deposit address, checked against what 1Click bound to it.
    func intentsRoute(_ from: String, _ to: String, _ amount: Decimal?, ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to)
        // The amount asked is the amount signed (a step before it in a chain may bring it); all of it = what's there
        // at its turn: now, or with what the steps before it bring.
        let (have, mark) = Self.dollarsAtTurn(held: usdc(on: from), ahead: ahead), moving = amount ?? have
        let shown = moving.map { (amount == nil ? mark : "") + Fmt.num($0) } ?? "all"
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        return MoveRoute(title: "Move \(shown) USDC · \(a) → \(b) · NEAR Intents",
                         footer: "NEAR Intents' 1Click: USDC goes to a deposit address its quote names, after 1Click confirms that address pays "
                            + "your own address on \(b) and refunds to \(a). Its solvers deliver in about a minute. Press Confirm.",
                         steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDC", "USDC on \(a)", fill(from),
                 money: moneyMove("USDC", on: from, by: moving.map { -$0 })),
            step("near", "BRIDGE · NEAR INTENTS", "\(shown) USDC", "1Click · ≈ a minute · deposit checked first", .near),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", "\(Self.landsMark(amount == nil ? mark : ""))\(moving.map { Fmt.num($0) } ?? "all") USDC", "your own address ✓", fill(to),
                 money: moving.map { moneyMove("USDC", on: to, by: $0, approx: true) } ?? []),
        ])
    }

    static func bridgeName(_ way: String) -> String { ["relay": "Relay", "cctp": "CCTP", "1click": "NEAR Intents", "layerzero": "LayerZero"][way] ?? way }

    /// What the bridge a move goes by lands, once quoted («≈ 0.9785 USDC»): the route's last step says it.
    func bridgeLands(_ ways: [BridgeWay]?) -> String? { ways?.first?.gets.components(separatedBy: " · ").first }

    /// The bridge step of a move between networks, once its bridges are quoted (quoteBridges): the one the move goes by
    /// with what it lands, then a row for each bridge — what it costs and how long it takes. `fallback` until then.
    func bridgeStep(_ ways: [BridgeWay]?, title: String, fallback: (logo: String, label: String, line: String)) -> ActivityBubble {
        guard let ways, let taken = ways.first else { return step(fallback.logo, fallback.label, title, fallback.line, .relay) }
        // «≈ 99.96 USDT · $0.04 · ≈ 3 s»: what lands is the step's title, the rest the bridge's row.
        func parts(_ w: BridgeWay) -> [String] { w.gets.components(separatedBy: " · ") }
        let rows = ways.map { "\(Self.bridgeName($0.way))\t" + parts($0).dropFirst().joined(separator: " · ") }
        return ActivityBubble(kind: "step", label: "BRIDGE · \(Self.bridgeName(taken.way).uppercased())", title: parts(taken).first ?? title,
                              lines: rows + ["prices now · asked again before signing"],
                              logo: ["cctp": "usdc", "1click": "near", "layerzero": "usdt"][taken.way] ?? "relay", fill: .relay, money: nil)
    }

    /// USDT from one of USDT0's networks to another, both our own address: Relay's swap of it, or — asked for by name —
    /// Tether's own bridge on LayerZero, the same amount for cents of gas after its wait.
    func usdtRoute(_ command: WalletCommand, _ from: String, _ to: String, _ amount: Decimal?, layerZero: Bool) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to)
        let source = EVMNetwork.named(from), usdt0 = source.flatMap { USDT0.on($0.rpc.chainId) }
        let have = heldUSDT(from), moving = amount.map { min($0, have ?? $0) } ?? have
        let there = EVMNetwork.named(to).flatMap { USDT0.on($0.rpc.chainId) }.flatMap { heldUSDC(to, $0.token) }
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        let shown = moving.map { Fmt.num($0) } ?? "all", wait = usdt0.map { USDT0.wait($0.minutes) } ?? "a while"
        let footer = layerZero
            ? "Tether's own bridge, USDT0 on LayerZero: \(usdt0?.approves == true ? "an exact approve, then " : "")one call on \(a) sends the USDT with LayerZero's fee in "
                + "\(source?.gasCoin ?? "ETH"), and the same amount is minted on \(b) in \(wait) — in transit on the portfolio until then. "
            : "Relay's swap of USDT for USDT: an exact approve and its deposit on \(a), checked before signing, seconds. Tether's own bridge on LayerZero "
                + "moves it for cents of gas but takes \(wait): say «via LayerZero» for it. "
        let quoted = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        return MoveRoute(title: "Move \(shown) USDT · \(a) → \(b)", footer: footer + "It pays only your own address on \(b). Press Confirm.", steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDT", "USDT on \(a)", fill(from),
                 money: have.flatMap { h in moving.map { [MoneyMove(place: a, symbol: "USDT", was: h, after: max(0, h - $0))] } } ?? []),
            bridgeStep(quoted, title: "\(shown) USDT",
                       fallback: layerZero ? ("usdt", "BRIDGE · LAYERZERO", "Tether's USDT0 · cents of gas · \(wait)") : ("relay", "BRIDGE · RELAY", "a few cents · seconds")),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", bridgeLands(quoted) ?? "≈ \(shown) USDT", "your own address ✓", fill(to),
                 money: there.flatMap { t in moving.map { [MoneyMove(place: b, symbol: "USDT", was: t, after: t + $0, approx: !layerZero)] } } ?? []),
        ])
    }

    /// Solana → Relay → our own address on Base, Arbitrum or Robinhood Chain.
    func outRoute(to place: String, amount: Decimal) -> MoveRoute {
        let name = WalletCommand.placeName(place)
        let stable = place == "robinhood" ? "USDG" : "USDC"
        let there = place == "robinhood" ? robinhood?.usdg : place == "hyperliquid" ? hl.map { $0.withdrawable + $0.spotUSDC } : usdc(on: place)
        let fill = RouteFill(rawValue: place) ?? .relay
        return MoveRoute(title: "Move \(Fmt.num(amount)) USDC · Solana → \(name)",
                         footer: "One Solana signature for the Relay bridge, checked and simulated before it’s signed, and it pays only your own address on \(name). Press Confirm.",
                         steps: [
            step("sol", "FROM · SOLANA", "\(Fmt.num(amount)) USDC", "USDC on Solana", .solana, money: moneyMove("USDC", on: "solana", by: -amount)),
            step("relay", "BRIDGE · RELAY", "\(Fmt.num(amount)) USDC", place == "tempo" ? "a few seconds · fees there come out of the USDC"
                 : place == "hyperliquid" ? "a few seconds · a first deposit pays Hyperliquid's ≈ $1 opening fee"
                 : "a few seconds · + \(EVMNetwork.named(place)?.gasCoin ?? "ETH") for gas when there's none", .relay),
            step(ModuleNetwork(place: place)?.logo ?? place, "TO · \(name.uppercased())", "≈ \(Fmt.num(amount)) \(stable)",
                 "your own address ✓", fill, money: there == nil ? [] : moneyMove(stable, on: place, by: amount, approx: true)),
        ])
    }

    /// Aave or Morpho on a network other than Base: USDC and gas already there are used, Solana brings only what's
    /// missing (ensureEVM); the executor checks everything before signing.
    func lendingRoute(_ amount: Decimal, morpho: Bool, network: String, ahead: [String: Decimal] = [:]) -> MoveRoute {
        let name = WalletCommand.placeName(network), coin = network == "polygon" ? "POL" : "ETH"
        let protocolName = morpho ? "Morpho" : "Aave"
        let (have, later) = dollars(on: network, ahead), short = max(0, amount - have)
        let gas = otherTokens.first { $0.chain == network && $0.native }?.amount ?? 0
        let needGas = gas < EVMNetwork.named(network).map { Decimal($0.gasFloor) / 1_000_000_000_000_000_000 } ?? 0
        let from = short > 0 || needGas
            ? [step("sol", "FROM · SOLANA", "\(Fmt.num(max(short, Decimal(string: "0.5")!))) USDC",
                    (have > 0 ? "\(Fmt.num(have)) \(later ? "on \(name) by its turn" : "already on \(name)") · " : "") + (solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""), .solana,
                    money: moneyMove("USDC", on: "solana", by: -max(short, Decimal(string: "0.5")!))),
               step("relay", "BRIDGE · RELAY", "USDC → \(name)", needGas ? "+ \(coin) for gas · ≈ 2 s" : "≈ 2 s", .relay,
                    money: later ? [] : moneyMove("USDC", on: network, by: max(short, Decimal(string: "0.5")!), approx: true))]
            : [step(ModuleNetwork(place: network)?.logo ?? "eth", "ON \(name.uppercased())", "\(later ? "≈ " : "")\(Fmt.num(have)) USDC", later ? "there by its turn, gas too" : "already there, gas too",
                    RouteFill(rawValue: network) ?? .relay, money: later ? [] : moneyMove("USDC", on: network, by: -amount))]
        return MoveRoute(title: "\(protocolName) · \(morpho ? "deposit" : "lend") \(Fmt.num(amount)) USDC on \(name)",
                         footer: (from.count > 1 ? "What's missing on \(name) comes from Solana over Relay, with \(coin) for gas when there's none, then two" : "Two")
                            + " \(name) transactions: approve exactly \(Fmt.num(amount)) USDC, then \(morpho ? "deposit, the shares coming to this wallet only" : "supply"). "
                            + "\(morpho ? "The vault's asset is" : "Pool and aToken are") re-read from \(name) first"
                            + (network == "ethereum" ? ". Ethereum's gas changes by the hour (cents to dollars): ask the chat «how much is gas?» for today's" : "") + ". Press Confirm.",
                         steps: from + [
            approve("\(Fmt.num(amount)) USDC", for: protocolName, logo: morpho ? "morpho" : "aave", morpho ? .morpho : .aave),
            morpho ? step("morpho", "MORPHO · \(name.uppercased())", "\(Fmt.num(amount)) USDC", "rate from the vault", .morpho,
                          money: vaultMove("Morpho", "USDC", was: lentElsewhere("Morpho", on: network), by: amount))
                   : step("aave", "AAVE V3 · \(name.uppercased())", "\(Fmt.num(amount)) USDC", "rate from the pool", .aave,
                          money: vaultMove("Aave", "USDC", was: lentElsewhere("Aave", on: network), by: amount)),
        ])
    }
}

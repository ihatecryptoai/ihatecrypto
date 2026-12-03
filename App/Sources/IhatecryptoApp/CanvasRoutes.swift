import DeFiKamino
import EVMChain
import Foundation
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import SwiftUI
import TradeExecution
import WalletCore

// The route cards a move draws on the canvas: each way money goes, its steps and what lands (Canvases.swift asks).
extension Workspace {
    /// Any wallet command without a drawn route still gets its card with Confirm: a pending move is never invisible.
    func fallbackRoute(_ command: WalletCommand) -> MoveRoute {
        MoveRoute(title: readable(Self.canvasTitle(command)),
                  footer: "Checked and simulated before it’s signed. Press Confirm. Cancel or “cancel” drops it.", steps: [])
    }

    /// USDC → native NEAR through NEAR Intents (1Click): from Solana, or from the EVM network holding it when Solana is
    /// short — the executor's own rule (Executor.nearSource), so the card names where the USDC really comes from.
    func buyNearRoute(_ usdc: Decimal) -> MoveRoute {
        let onSolana = self.usdc(on: "solana") ?? 0
        let src = Executor.nearSource(usdc: usdc, onSolana: onSolana, held: { self.usdc(on: $0) })
        let near = markets["NEAR"].map { usdc / $0.markPx }
        let from = src?.name ?? "Solana"
        return MoveRoute(title: "Buy NEAR for \(Fmt.num(usdc)) USDC",
                         footer: "One transfer on \(from): exactly this USDC to the 1Click deposit address the quote names, checked before signing\(src == nil ? "" : "; a refund comes back to your own address there"). Native NEAR arrives on your NEAR account in ≈ 30–50 s. Press Confirm.",
                         steps: [
            step(src?.key ?? "sol", "FROM · \(from.uppercased())", "\(Fmt.num(usdc)) USDC",
                 src == nil ? "" : "Solana has only \(Fmt.num(onSolana)) · straight from \(from), no bridge", src == nil ? .solana : .relay,
                 money: moneyMove("USDC", on: src?.key ?? "solana", by: -usdc)),
            step("near", "SWAP · NEAR INTENTS", "1Click", "the quote is checked before signing", .relay),
            step("near", "TO · NEAR", near.map { "≈ \(Fmt.num($0, maxFraction: 4)) NEAR" } ?? "NEAR", "your own NEAR account ✓", .near,
                 money: near.map { nearMove(by: $0, approx: true) } ?? []),
        ])
    }

    /// USDC → native bitcoin at the wallet's own address through 1Click: from Solana, or from the EVM network holding it
    /// when Solana is short (Executor.nearSource, the executor's own rule).
    func buyBitcoinRoute(_ usdc: Decimal) -> MoveRoute {
        let onSolana = self.usdc(on: "solana") ?? 0
        let src = Executor.nearSource(usdc: usdc, onSolana: onSolana, held: { self.usdc(on: $0) })
        // 1Click's fixed payout fee (1,900 sat, 2026-11-21) comes off what lands.
        let btc = markets["BTC"].map { max(0, usdc / $0.markPx - Decimal(1_900) / 100_000_000) }
        let from = src?.name ?? "Solana"
        return MoveRoute(title: "Buy native bitcoin for \(Fmt.num(usdc)) USDC",
                         footer: "One transfer on \(from): exactly this USDC to the 1Click deposit address the quote names, checked before signing. Native BTC on the Bitcoin network, not a wrapped token, lands at your own Bitcoin address in ≈ 8 minutes, less 1Click's payout fee of ≈ 0.000019 BTC. «In transit» follows it. Press Confirm.",
                         steps: [
            step(src?.key ?? "sol", "FROM · \(from.uppercased())", "\(Fmt.num(usdc)) USDC",
                 src == nil ? "" : "Solana has only \(Fmt.num(onSolana)) · straight from \(from), no bridge", src == nil ? .solana : .relay,
                 money: moneyMove("USDC", on: src?.key ?? "solana", by: -usdc)),
            step("near", "SWAP · NEAR INTENTS", "1Click", "the quote is checked before signing", .relay),
            step("btc", "TO · BITCOIN", btc.map { "≈ \(Fmt.num($0, maxFraction: 8)) BTC" } ?? "BTC", "native BTC, not a wrapper · your own address ✓", .bitcoin,
                 money: btc.map { bitcoinMove(by: $0, approx: true) } ?? []),
        ])
    }

    /// Native bitcoin from the wallet's own address → USDC on Solana through 1Click; «all» less the network fee.
    func sellBitcoinRoute(_ asked: Decimal?) -> MoveRoute {
        let amount = asked ?? bitcoinSpendable, usd = markets["BTC"].map { amount * $0.markPx }
        return MoveRoute(title: "Sell \(asked.map { Fmt.num($0, maxFraction: 8) } ?? "all") BTC for USDC on Solana",
                         footer: "One Bitcoin transaction, built and signed by the signer: exactly this BTC to the 1Click deposit address the quote names, checked before signing, the rest back to your own address\(asked == nil ? ", all of it less the network fee" : ""). USDC lands on Solana after the bitcoin confirms, usually 15–30 minutes. «In transit» follows it. Press Confirm.",
                         steps: [
            step("btc", "FROM · BITCOIN", "\(Fmt.num(amount, maxFraction: 8)) BTC", usd.map { "≈ \(Fmt.usd($0)) · plus the network fee" } ?? "plus the network fee", .bitcoin,
                 money: bitcoinMove(by: -amount)),
            step("near", "SWAP · NEAR INTENTS", "1Click", "the quote is checked before signing", .relay),
            step("sol", "ARRIVES · ≈ 15–30 MIN", "→ Solana", "after one confirmation", .near),
            step("sol", "TO · SOLANA", usd.map { "≈ \(Fmt.num($0.rounded(2, .plain))) USDC" } ?? "USDC", "your own address ✓", .solana,
                 money: usd.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
        ])
    }

    /// The wallet's own bitcoin to a saved Bitcoin address: one transaction the signer builds, the rest back to itself.
    func bitcoinOutRoute(to entry: SavedAddress, amount asked: Decimal?) -> MoveRoute {
        let amount = asked ?? bitcoinSpendable
        let usd = markets["BTC"].map { amount * $0.markPx }, ends = AddressCheck.ends(entry.address)
        return MoveRoute(title: "Send \(asked.map { Fmt.num($0, maxFraction: 8) } ?? "all") BTC to \(entry.name)",
                         footer: "One Bitcoin transaction from your own address, built and signed by the signer: \(asked == nil ? "all of it less the network fee" : "exactly this BTC") to this saved address, the rest back to you, the fee at the network's rate now. It confirms in ≈ 10–30 minutes. Press Confirm.",
                         steps: [
            step("btc", "FROM · BITCOIN", "\(Fmt.num(amount, maxFraction: 8)) BTC", usd.map { "≈ \(Fmt.usd($0)) · plus the network fee" } ?? "plus the network fee", .bitcoin,
                 money: bitcoinMove(by: -amount)),
            step("btc", "TO · \(entry.label?.uppercased() ?? "SAVED ADDRESS")", entry.name, "\(ends.start) … \(ends.end)", .bitcoin, address: entry.address),
        ], warning: firstSendWarning(entry))
    }

    /// The wallet's own waiting Bitcoin send again at a higher fee (replace-by-fee): the same recipients, the extra fee from
    /// its change. nil when no send of ours waits.
    func bumpBitcoinRoute(_ txid: String?, rate asked: UInt64?) -> MoveRoute? {
        // A named send is that one or none: never another send's numbers under its Confirm.
        guard let w = txid.map({ id in bitcoinBumpable.first { $0.id == id } }) ?? bitcoinBumpable.first else { return nil }
        let rate = min(asked ?? Executor.bumpRate(w, market: bitcoinFeeRate), BitcoinSpend.maxFeeRate)
        let fee = max(rate * w.vsize, w.fee + w.vsize)
        let extra = Decimal(fee - w.fee) / 100_000_000, usd = markets["BTC"].map { extra * $0.markPx }
        return MoveRoute(title: "Speed up the bitcoin send",
                         footer: "The same send again with a higher fee, built and signed by the signer: it checks it signed the waiting one itself, keeps every recipient and amount, and takes the extra fee from the change. Miners take the faster one, and the waiting one drops out. Press Confirm.",
                         steps: [
            step("btc", "WAITING · \(w.rate) sat/vB", "\(BitcoinAccount.btc(w.out)) BTC", "fee \(BitcoinAccount.btc(w.fee)) BTC now", .bitcoin),
            step("btc", "AGAIN · \(rate) sat/vB", "+\(Fmt.num(extra, maxFraction: 8)) BTC fee", usd.map { "≈ \(Fmt.usd($0)) more · from the change" } ?? "from the change", .bitcoin,
                 money: bitcoinMove(by: -extra)),
        ])
    }

    /// Native NEAR → USDC on Solana through NEAR Intents (1Click); «all» keeps ≈ 0.09 NEAR: storage, and prepaid gas
    /// at NEAR's pessimistic price (NearTransaction.intentDepositOverhead), most of which comes back after the sale.
    /// NEAR for USDC through 1Click, on Solana or (`to`) at our address on Base, Arbitrum or Ethereum.
    func sellNearRoute(_ asked: Decimal?, to: String? = nil) -> MoveRoute {
        // Only the native NEAR is sold (Executor.sellNear): wNEAR on the account isn't in «all».
        let amount = asked ?? max(0, nearNative - Decimal(string: "0.09")!)
        let usd = markets["NEAR"].map { amount * $0.markPx }
        let name = to.map(WalletCommand.placeName) ?? "Solana", logo = to.flatMap { ModuleNetwork(place: $0)?.logo } ?? "sol"
        let fill = to.flatMap { RouteFill(rawValue: $0) } ?? .solana
        return MoveRoute(title: "Sell \(Fmt.num(amount, maxFraction: 4)) NEAR for USDC on \(name)",
                         footer: "One NEAR transaction: exactly this NEAR, wrapped and sent to the 1Click deposit address the quote names, checked before signing. USDC arrives at your own address on \(name) in ≈ 30–40 s. The card says each step of 1Click's as it goes. Press Confirm.",
                         steps: [
            step("near", "FROM · NEAR", "\(Fmt.num(amount, maxFraction: 4)) NEAR", usd.map { "≈ \(Fmt.usd($0)) · ≈ 0.09 NEAR stays for storage and gas, most of it back after" } ?? "", .near,
                 money: nearMove(by: -amount)),
            step("near", "SWAP · NEAR INTENTS", "1Click", "the quote is checked before signing", .relay),
            step(logo, "ARRIVES · ≈ 30–40 S", "→ \(name)", "1Click sends the USDC over", .near),
            step(logo, "TO · \(name.uppercased())", usd.map { "≈ \(Fmt.num($0.rounded(2, .plain))) USDC" } ?? "USDC",
                 "your own address ✓", fill, money: usd.map { moneyMove("USDC", on: to ?? "solana", by: $0, approx: true) } ?? []),
        ])
    }

    /// NEAR to a saved NEAR account, or the whole NEAR account closed into it.
    func nearOutRoute(to name: String, amount asked: Decimal?, close: Bool) -> MoveRoute? {
        guard let entry = savedAddress(name, on: .near) else { return nil }
        // What really leaves: the native NEAR. wNEAR stays where it is, and a close is refused while any is held
        // (Executor.nearCloseRefusal): the card says so before Confirm, not the refusal after it.
        let amount = close ? nearNative : asked ?? max(0, nearNative - Decimal(string: "0.012")!)
        let usd = markets["NEAR"].map { amount * $0.markPx }
        let ends = AddressCheck.ends(entry.address)
        let wrapped = close && nearWrapped >= Decimal(string: "0.01")!
            ? "The account also holds \(Fmt.num(nearWrapped, maxFraction: 4)) wNEAR, which closing would leave behind: ihatecrypto won't close it while it does. «send all NEAR to \(entry.name)» moves the NEAR and keeps the account."
            : nil
        return MoveRoute(title: close ? "Close the NEAR account into \(entry.name)" : "Send \(Fmt.num(amount, maxFraction: 4)) NEAR to \(entry.name)",
                         footer: (close
                            // Only NEAR itself moves with the account (Executor.nearCloseRefusal): «everything» was said over wNEAR too.
                            ? "One NEAR transaction: your NEAR account is deleted and NEAR sends all the NEAR on it to \(entry.name). wNEAR and other tokens don't go with it: while the account holds any, ihatecrypto won't close it. The \(Presence.short) prompt says it in plain words first, and buying NEAR later opens the account again. "
                            : "One NEAR transfer, built and signed by the signer, and only this saved address may receive it. ")
                            + "Press Confirm.",
                         steps: [
            step("near", "FROM · NEAR", "\(Fmt.num(amount, maxFraction: 4)) NEAR",
                 usd.map { "≈ \(Fmt.usd($0))" + (close ? " · all its NEAR" : asked == nil ? " · ≈ 0.012 NEAR stays" : "") } ?? "", .near,
                 money: nearMove(by: -amount)),
            step(entry.network.logo, "TO · \(entry.label?.uppercased() ?? "SAVED ADDRESS")", entry.name, "\(ends.start) … \(ends.end)", .near, address: entry.address),
        ], warning: wrapped ?? firstSendWarning(entry))
    }

    /// «Send a small test amount first»: for someone else's address the first time — never for one of the user's own wallets.
    func firstSendWarning(_ entry: SavedAddress) -> String? {
        guard entry.lastSent == nil, !isOwnWallet(entry.address) else { return nil }
        return "First transfer to this address. Sending a small test amount first is the safe habit."
    }

    /// One of this Mac's wallets (Main, Test, Automation, a Ledger), by its Solana, EVM or NEAR address.
    func isOwnWallet(_ address: String) -> Bool {
        let a = address.lowercased()
        return wallets.contains { [$0.solana, $0.evm, $0.near, $0.bitcoin].contains { $0?.lowercased() == a } }
    }

    /// USDC to a saved address on its network, as every other transfer is drawn (it had a board of its own, in an older
    /// look, 2026-10-14).
    func transferRoute(_ entry: SavedAddress, _ amount: Decimal) -> MoveRoute {
        let net = entry.network, ends = AddressCheck.ends(entry.address), fill = RouteFill(rawValue: net.rawValue) ?? .check
        let free = usdc(on: net.rawValue)
        // What a new Hyperliquid account keeps goes on top, and the card says it before Confirm, as the signature will.
        let hl = Self.hlOpening(amount, to: entry.name, net == .hyperliquid ? hlRecipients[entry.address.lowercased()] : nil)
        let goes = amount + hl.extra
        // Solana comes up only when the money there is short: a plain transfer is a plain transfer. Hyperliquid too: the
        // card said «no bridge» over $3.96 for a 150 send, and the move failed at the signature (2026-10-22).
        let line = free.map { $0 < goes && net != .solana ? "\(Fmt.num(goes - $0)) USDC short: it comes from Solana first"
            : net == .hyperliquid ? hl.line ?? "perp balance · no bridge, no gas" : "free: \(Fmt.num($0)) USDC" } ?? ""
        // What Solana gives for it, the bridge fee on top.
        let short = max(0, goes - (free ?? goes))
        let bridged = net != .solana && short > 0 && (solana?.usdc ?? 0) >= short ? moneyMove("USDC", on: "solana", by: -short, approx: true) : []
        let saved = addressBook.first { $0.id == entry.id }
        let warnings = [
            hl.warning,
            saved.flatMap { $0.network != net ? "Saved for \($0.network.title), sent on \(net.title) to the same address. Your own wallet has it there too, but an exchange's deposit address may not — check that it takes \(net.title)." : nil },
            firstSendWarning(entry),
        ].compactMap { $0 }
        return MoveRoute(title: "Send \(Fmt.num(amount)) USDC to \(entry.name)",
                         footer: (isOwnWallet(entry.address) ? "To your own wallet «\(entry.name)», one transfer on \(net.title)."
                                  : "Only this saved address may receive the money: the guard and the signer check it, the simulation must show exactly \(Fmt.num(goes)) USDC leaving.")
                            + (net == .ethereum ? " Ethereum mainnet: the fee is in ETH and can be dollars. It's bought for you if the wallet has none there." : "")
                            + hl.footer + " Press Confirm.",
                         steps: [
            step(net.logo, "FROM · \(net.title.uppercased())", "\(Fmt.num(goes)) USDC", line, fill, money: bridged + moneyMove("USDC", on: net.rawValue, by: -goes)),
            step(net.logo, "TO · \(entry.label?.uppercased() ?? "SAVED ADDRESS")", entry.name, "\(ends.start) … \(ends.end)" + hl.to, fill, address: entry.address),
        ], warning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
    }

    /// What a Hyperliquid send card adds for its recipient: the dollar a new account keeps on top, or that Hyperliquid
    /// didn't say (Confirm asks again, and sends nothing without an answer). Open, or still asking: nothing.
    static func hlOpening(_ amount: Decimal, to name: String, _ state: HLRecipient?)
        -> (extra: Decimal, line: String?, to: String, warning: String?, footer: String) {
        let asked = Fmt.num(amount)
        switch state {
        case .new?:
            return (1, "\(asked) arrive · 1 opens \(name)’s account, once", " · new on Hyperliquid",
                    "\(name)’s Hyperliquid account is new: Hyperliquid keeps 1 USDC of the first transfer to it, so 1 more goes and the \(asked) asked arrive.",
                    " The signature is for \(Fmt.num(amount + 1)) USDC: \(asked) for \(name) and 1 that Hyperliquid keeps once.")
        case .unknown?:
            return (0, nil, "", "Couldn’t ask Hyperliquid whether \(name)’s account is new. A new one keeps 1 USDC of the first transfer. "
                    + "It’s asked again at Confirm, and with no answer then, nothing is sent.", "")
        case .open?, .checking?, nil:
            return (0, nil, "", nil, "")
        }
    }

    /// SOL to a saved Solana address.
    func solOutRoute(to name: String, amount: Decimal) -> MoveRoute? {
        guard let entry = savedAddress(name, on: .solana) else { return nil }
        let ends = AddressCheck.ends(entry.address)
        return MoveRoute(title: "Send \(Fmt.num(amount, maxFraction: 9)) SOL to \(entry.name)",
                         footer: "One Solana transfer: only this saved address may receive it, and the simulation must show exactly this SOL leaving plus the fee. Press Confirm.",
                         steps: [
            step("sol", "FROM · SOLANA", "\(Fmt.num(amount, maxFraction: 9)) SOL", solana.map { "free: \(Fmt.num($0.sol, maxFraction: 6)) SOL" } ?? "", .solana,
                 money: moneyMove("SOL", on: "solana", by: -amount)),
            step("sol", "TO · \(entry.label?.uppercased() ?? "SAVED ADDRESS")", entry.name, "\(ends.start) … \(ends.end)", .solana, address: entry.address),
        ], warning: firstSendWarning(entry))
    }

    /// A token as it is to a saved address, on one network: what the portfolio last read of it there, when it has.
    func tokenOutRoute(to name: String, token: String, amount: Decimal?, network: String?) -> MoveRoute? {
        guard let (entry, net) = try? tokenRecipient(name, network: network) else { return nil }
        let ends = AddressCheck.ends(entry.address), place = AddressCheck.Network(rawValue: net)
        let fill = RouteFill(rawValue: net) ?? .check, logo = place?.logo ?? "sol"
        let held = holdings.first { $0.chain == net && ($0.symbol.lowercased() == token.lowercased() || $0.contract.lowercased() == token.lowercased()) }
        // All of it reads as the number held, «all available» under it.
        let what = amount.map { "\(Fmt.num($0, maxFraction: 9)) \(held?.symbol ?? token)" } ?? held.map { "\(Fmt.num($0.amount, maxFraction: 9)) \($0.symbol)" } ?? "all \(token)"
        // All of a network's own coin: everything but the fee; on Solana the empty token accounts close and their rent goes too.
        let coin = token.uppercased() == (net == "solana" ? "SOL" : EVMNetwork.named(net)?.gasCoin)
        let all = amount == nil && coin ? " All of it but the fee" + (net == "solana" ? ". The wallet's empty token accounts close and their rent goes too." : ".") : ""
        return MoveRoute(title: "Send \(what) to \(entry.name)",
                         footer: "One transfer on \(place?.title ?? net), the token as it is: only this saved address may receive it.\(all) Press Confirm.",
                         steps: [
            step(logo, "FROM · \((place?.title ?? net).uppercased())", what, amount == nil ? (held == nil ? "" : "all available") : held.map { "held: \(Fmt.num($0.amount, maxFraction: 6)) \($0.symbol)" } ?? "", fill,
                 money: held.map { h in [MoneyMove(place: WalletCommand.placeName(net), symbol: h.symbol, was: h.amount, after: max(0, h.amount - (amount ?? h.amount)))] }
                    ?? moneyMove(token, on: net, by: amount.map { -$0 })),
            step(logo, "TO · \(entry.label?.uppercased() ?? "SAVED ADDRESS")", entry.name, "\(ends.start) … \(ends.end)", fill, address: entry.address),
        ], warning: firstSendWarning(entry))
    }

    func withdrawRoute(_ asked: Decimal?) -> MoveRoute {
        let free = hl?.withdrawable
        let amount = asked ?? free
        return MoveRoute(title: "Withdraw · \(amount.map { Fmt.num($0) } ?? "all") USDC to Solana",
                         footer: "Signed with the main key — the trading key can’t withdraw. Press Confirm. Cancel or “cancel” drops it.", steps: [
            step("hype", "FROM · HYPERLIQUID", amount.map { "\(Fmt.num($0)) USDC" } ?? "—",
                 "position margin isn’t touched", .hyperliquid, money: amount.map { moneyMove("USDC", on: "hyperliquid", by: -$0) } ?? []),
            step("relay", "BRIDGE · RELAY", amount.map { "\(Fmt.num($0)) USDC" } ?? "—", "≈ 4 s · small Relay fee", .relay),
            step("sol", "TO · SOLANA", amount.map { "≈ \(Fmt.num($0)) USDC" } ?? "—",
                 "your own address ✓", .solana, money: amount.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
        ])
    }

    /// Aave, or Morpho's vault: the same way in on Base.
    func aaveRoute(_ amount: Decimal, morpho: Bool = false, network: String = "base", ahead: [String: Decimal] = [:]) -> MoveRoute {
        guard network == "base" else { return lendingRoute(amount, morpho: morpho, network: network, ahead: ahead) }
        let (onBase, later) = dollars(on: "base", ahead)
        let short = max(0, amount - onBase)
        let needGas = (base?.eth ?? 0) < Decimal(string: "0.000005")!
        let bridging = short > 0 || needGas
        let apy = (morpho ? morphoAPY : aaveAPY).map { "≈ \(Fmt.num($0.rounded(2, .plain)))% a year" } ?? "rate from the pool"
        var steps: [ActivityBubble] = []
        if bridging {
            let over = max(short, needGas ? Decimal(string: "0.5")! : 0), sends = over + (needGas ? Decimal(string: "0.14")! : Decimal(string: "0.03")!)
            steps.append(step("sol", "FROM · SOLANA", solana.map { "\(Fmt.num($0.usdc)) USDC" } ?? "—",
                              "sends ≈ \(Fmt.num(sends)) USDC", .solana, money: moneyMove("USDC", on: "solana", by: -sends, approx: true)))
            steps.append(step("relay", "BRIDGE · RELAY", "\(Fmt.num(over)) USDC → Base",
                              needGas ? "+ $0.03 of ETH for gas · ≈ 2 s" : "≈ 2 s", .relay, money: later ? [] : moneyMove("USDC", on: "base", by: over, approx: true)))
            if needGas { steps.append(step("base", "GAS · COMES ALONG", "≈ $0.03 of ETH", "there’s no ETH on Base yet · it comes with the bridge", .base)) }
        } else {
            steps.append(step("base", "ON BASE", "\(later ? "≈ " : "")\(Fmt.num(onBase)) USDC", later ? "there by its turn, gas too" : "already there, gas too", .base,
                              money: later ? [] : moneyMove("USDC", on: "base", by: -amount)))
        }
        steps.append(approve("\(Fmt.num(amount)) USDC", for: morpho ? "Morpho" : "Aave", logo: morpho ? "morpho" : "aave", morpho ? .morpho : .aave))
        steps.append(morpho ? step("morpho", "MORPHO · \(MorphoVault.name.uppercased())", "\(Fmt.num(amount)) USDC", apy, .morpho,
                                   money: vaultMove("Morpho", "USDC", was: base?.morpho ?? 0, by: amount))
                            : step("aave", "AAVE V3 · BASE", "\(Fmt.num(amount)) USDC", apy, .aave, money: vaultMove("Aave", "USDC", was: base?.aave ?? 0, by: amount)))
        return MoveRoute(title: morpho ? "Morpho · deposit \(Fmt.num(amount)) USDC on Base" : "Aave · lend \(Fmt.num(amount)) USDC on Base",
                         footer: (bridging ? "One Solana signature for the bridge, then " : "")
                            + "two on Base: approve exactly \(Fmt.num(amount)) USDC, then \(morpho ? "deposit, the shares coming to this wallet only" : "supply"). "
                            + "\(morpho ? "The vault’s asset is" : "Pool and rate are") re-read from Base first. Press Confirm.",
                         steps: steps)
    }

    /// Any other move between the user's own places: where from, where to, in the places' colors.
    func ends(_ c: WalletCommand) -> (ActivityBubble, ActivityBubble)? {
        func n(_ d: Decimal?) -> String { d.map { Fmt.num($0, maxFraction: 6) } ?? "all" }
        let solUSDC = solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""
        let solSOL = solana.map { "free: \(Fmt.num($0.sol, maxFraction: 4)) SOL" } ?? ""
        switch c {
        case .lendDeposit(let s, let x):
            let a = x ?? heldForAll(s, fill: .solana)?.0
            return (step(s == "SOL" ? "sol" : "usdc", "FROM · SOLANA", "\(n(x)) \(s)", s == "SOL" ? solSOL : solUSDC, .solana, money: moneyMove(s, on: "solana", by: a.map { -$0 })),
                    step("jup", "INTO · JUPITER LEND", "\(n(x)) \(s)", "earns the vault rate · withdraw any time", .jupiter,
                         money: s == "USDC" ? vaultMove("Jupiter Lend", s, was: lent("USDC"), by: a) : []))
        case .lendWithdraw(let s, let x):
            let held = lent(s), x = x ?? (held > 0 ? held : nil)
            return (step("jup", "FROM · JUPITER LEND", "\(n(x)) \(s)", held > 0 ? "in the vault: \(Fmt.num(held, maxFraction: 6)) \(s)" : "", .jupiter,
                         money: s == "USDC" ? vaultMove("Jupiter Lend", s, was: held, by: x.map { -$0 }) : []),
                    step(s == "SOL" ? "sol" : "usdc", "TO · SOLANA", "\(n(x)) \(s)", "your wallet", .solana, money: x.map { moneyMove(s, on: "solana", by: $0) } ?? []))
        // Backpack's stocks: collateral on Kamino's Backpack market, out of the wallet and back.
        case .kamino(let into, let s, let x) where WalletCommand.kaminoStockMints[s] != nil:
            // «All» with its number (the owner: «надо писать алл и кол-во»): what the wallet holds, or what Kamino does.
            let all = x == nil ? into ? heldOnSolana(s) : kaminoLoan?.collateral.first { $0.symbol == s }?.tokens : nil
            let what = x.map { "\(n($0)) \(s)" } ?? all.map { "all \(Fmt.num($0, maxFraction: 6)) \(s)" } ?? "all \(s) · reading…"
            let moved = x ?? all
            let wallet = step(stockLogo(s), into ? "FROM · SOLANA" : "TO · SOLANA", what, into ? "" : "your wallet", .solana,
                              money: moved.map { moneyMove(s, on: "solana", by: into ? -$0 : $0) } ?? [])
            let kamino = step("kamino", into ? "COLLATERAL · KAMINO" : "FROM · KAMINO", what,
                              into ? "Backpack market · earns nothing · borrow USDC against it" : "the collateral back, and a loan on it is paid first", .kamino,
                              money: moved.map { vaultMove("Kamino", s, was: kaminoLoan?.collateral.first { c in c.symbol == s }?.tokens ?? 0, by: into ? $0 : -$0) } ?? [])
            return into ? (wallet, kamino) : (kamino, wallet)
        case .kamino(true, let s, let x):
            let a = x ?? heldForAll(s, fill: .solana)?.0
            return (step(s == "SOL" ? "sol" : "usdc", "FROM · SOLANA", "\(n(x)) \(s)", s == "SOL" ? solSOL : solUSDC, .solana, money: moneyMove(s, on: "solana", by: a.map { -$0 })),
                    step("kamino", "INTO · KAMINO LEND", "\(n(x)) \(s)", "first deposit pays ≈ 0.03 SOL rent", .kamino,
                         money: s == "USDC" ? vaultMove("Kamino Lend", s, was: kamino, by: a) : []))
        case .kamino(false, let s, let x):
            let vault = kaminoVault(s)
            // All of a coin on the main market reads as what Kamino holds of it, never the wallet's: «all SOL» read 0.108
            // in the wallet while 0.05 was up there.
            // `kamino` is every main-market deposit's dollars (SOL up as collateral too): only a fallback for USDC.
            let x = x ?? vault?.tokens ?? kaminoMainLoan?.collateral.first { $0.symbol == s }?.tokens ?? (s == "USDC" && kamino > 0 ? kamino : nil)
            return (step("kamino", vault == nil ? "FROM · KAMINO LEND" : "FROM · KAMINO EARN", "\(n(x)) \(s)", vault.map { "\($0.name): \($0.amount ?? "")" } ?? "", .kamino,
                         money: vault == nil && s == "USDC" ? vaultMove("Kamino Lend", s, was: kamino, by: x.map { -$0 }) : []),
                    step(s == "SOL" ? "sol" : "usdc", "TO · SOLANA", "\(n(x)) \(s)", "your wallet", .solana, money: x.map { moneyMove(s, on: "solana", by: $0) } ?? []))
        case .stake(let x):
            return (step("sol", "FROM · SOLANA", "\(n(x)) SOL", solSOL, .solana, money: moneyMove("SOL", on: "solana", by: x.map { -$0 })),
                    step("jitosol", "INTO · JITOSOL", "liquid staking", "earns the staking yield · swap back any time", .jito))
        case .unstake(let x):
            return (step("jitosol", "FROM · JITOSOL", "\(n(x)) JitoSOL", "", .jito, money: moneyMove("JitoSOL", on: "solana", by: x.map { -$0 })),
                    step("sol", "TO · SOLANA", "SOL", "your wallet", .solana))
        case .hlp(true, let x):
            let a = x ?? hl?.withdrawable
            return (step("hype", "FROM · HYPERLIQUID", "\(n(x)) USDC", hl.map { "free: \(Fmt.usd($0.withdrawable))" } ?? "", .hyperliquid,
                         money: moneyMove("USDC", on: "hyperliquid", by: a.map { -$0 })),
                    step("hype", "INTO · HLP VAULT", "\(n(x)) USDC", "min $5 · 4-day lockup", .hlp, money: vaultMove("HLP vault", "USDC", was: hlp.equity, by: a)))
        case .hlp(false, let x):
            let a = x ?? (hlp.equity > 0 ? hlp.equity : nil)
            return (step("hype", "FROM · HLP VAULT", "\(n(x)) USDC", "", .hlp, money: vaultMove("HLP vault", "USDC", was: hlp.equity, by: a.map { -$0 })),
                    step("hype", "TO · HYPERLIQUID", "USDC", "trading balance", .hyperliquid, money: a.map { moneyMove("USDC", on: "hyperliquid", by: $0) } ?? []))
        case .buy(let a, let u):
            return (step("usdc", "FROM · SOLANA", "\(n(u)) USDC", solUSDC, .solana, money: moneyMove("USDC", on: "solana", by: u.map { -$0 })),
                    step(TokenLogo.name(forAsset: a.symbol) ?? "usdc", "BUY · JUPITER", a.mint == SpotAsset.cbBTC.mint ? "cbBTC" : a.symbol,
                         // cbBTC says what it is in place of «simulated first», which the line under the cards says too.
                         a.mint == SpotAsset.cbBTC.mint
                            ? (["wrapped BTC, not native"] + (quotedGets(c)?.components(separatedBy: " · ").dropFirst() ?? [])).joined(separator: " · ")
                            : quotedGets(c).map { ($0.components(separatedBy: " · ").dropFirst() + ["simulated first"]).joined(separator: " · ") } ?? "best route, simulated first",
                         .jupiter, money: boughtMove(c, a)))
        case .jupiterDCA(let a, let u, let o, let e):
            let orders = o ?? u.map(WalletCommand.jupiterDCAOrders) ?? 2
            return (step("usdc", "FROM · SOLANA", "\(n(u)) USDC", solUSDC + (solUSDC.isEmpty ? "" : " · ") + "all goes in now", .solana,
                         money: moneyMove("USDC", on: "solana", by: u.map { -$0 })),
                    step(TokenLogo.name(forAsset: a.symbol) ?? "jup", "EVERY \(WalletCommand.everyText(e).uppercased()) · JUPITER DCA",
                         "\(orders) × \(u.map { Fmt.num($0 / Decimal(orders)) } ?? "?") USDC → \(a.symbol)",
                         "Jupiter's keepers buy on-chain, the first now · 0.1% fee · cancel any time", .jupiter))
        case .jupiterDCACancel(let a):
            return (step("jup", "FROM · JUPITER DCA", a.map { "\($0.symbol) orders" } ?? "all orders", "what they haven't spent", .jupiter),
                    step("usdc", "TO · SOLANA", "USDC", "your wallet · the ≈ 0.005 SOL rent too", .solana))
        case .sellStock(let s, let x):
            // In dollars: what is held (or asked) at the last price, and about as much USDG back.
            let stock = robinhood?.stocks.first { $0.symbol.uppercased() == s.uppercased() || $0.address.lowercased() == s.lowercased() }
            let token = favoriteToken(s)
            let held = stock?.amount ?? token.flatMap { tokenBalances[$0.id] }
            let price = stock?.price ?? token.flatMap { tokenInfo[$0.id]?.priceUSD }
            let amount = x ?? held
            let usd = amount.flatMap { a in price.map { a * $0 } }
            let name = s.hasPrefix("0x") ? (token?.symbol ?? tokenLabel(s)) : s.uppercased()
            return (step(stock != nil || !s.hasPrefix("0x") ? "stock:\(name)" : "robinhood", "SELL · UNISWAP",
                         usd.map { "≈ \(Fmt.usd($0)) of \(name)" } ?? "\(n(x)) \(tokenLabel(s))",
                         amount.map { "\(Fmt.num($0, maxFraction: 6)) \(name) · Robinhood Chain" } ?? "Robinhood Chain", .robinhood),
                    step("usdg", "TO · USDG", usd.map { "≈ \(Fmt.num($0.rounded(2, .plain))) USDG" } ?? "USDG",
                         "on Robinhood Chain · then “move USDG from Robinhood to Solana”", .robinhood))
        case .sell(let a, let x):
            // What is held, so «sell all JUP» shows how much «all» is (the line was empty).
            let held = a.symbol == "SOL" ? solana?.sol
                : solana?.tokens.first { $0.contract == a.mint || (a.mint.isEmpty && $0.symbol.uppercased() == a.symbol.uppercased()) }?.amount
            return (step(TokenLogo.name(forAsset: a.symbol) ?? "usdc", "SELL · JUPITER", "\(n(x)) \(a.symbol)",
                         x == nil && held != nil ? "" : held.map { "held: \(Fmt.num($0, maxFraction: 6)) \(a.symbol)" } ?? "best route, simulated first", .jupiter,
                         money: held.map { h in [MoneyMove(place: "Solana", symbol: a.symbol, was: h, after: max(0, h - (x ?? h)))] } ?? []),
                    step("usdc", "TO · SOLANA", "USDC", quotedGets(c).map { "≈ \($0) · your wallet" } ?? "your wallet", .solana))
        default:
            return nil
        }
    }

    /// A Robinhood Stock Token bought with USDC from Solana: bridge, then Uniswap on Robinhood Chain.
    /// A token's name for people: «AI (0x2E8c…1e18)», with ⚠ before a symbol that imitates another; the contract
    /// shortened until its symbol is known.
    func tokenLabel(_ symbolOrContract: String) -> String {
        guard symbolOrContract.hasPrefix("0x") else { return symbolOrContract }
        let short = "\(symbolOrContract.prefix(6))…\(symbolOrContract.suffix(4))"
        guard let symbol = tokenSymbol(symbolOrContract) else { return short }
        return "\(TokenLookup.suspicious(symbol, contract: symbolOrContract, genuine: Self.genuineContracts) ? "⚠ " : "")\(symbol) (\(short))"
    }

    /// A contract's symbol: the favorite's, else one learned before. An unknown one is looked up once (DexScreener)
    /// and shows as soon as it's found.
    func tokenSymbol(_ contract: String) -> String? {
        let key = contract.lowercased()
        if let s = favoriteToken(contract)?.symbol ?? tokenNames[key] { return s }
        if tokenNamesAsked.insert(key).inserted { Task { await learnTokenName(contract) } }
        return nil
    }

    /// A contract or mint typed after «@» in the chat's field: what DexScreener knows of it, asked once. The user typed it
    /// there to look it up, so it goes out; its ticker is learned for the cards and the chat.
    func lookUpContract(_ address: String) async {
        guard contractLookups[address] == nil else { return }
        try? await Task.sleep(for: .milliseconds(300))   // the field still being typed or pasted into
        guard !Task.isCancelled else { return }
        let found = (try? await TokenLookup.lookup(address)) ?? []
        contractLookups[address] = found
        if let symbol = found.first?.symbol, favoriteToken(address) == nil { tokenNames[address.lowercased()] = symbol }
    }

    func learnTokenName(_ contract: String) async {
        let key = contract.lowercased()
        guard favoriteToken(contract) == nil, tokenNames[key] == nil,
              let symbol = try? await TokenLookup.lookup(contract).first?.symbol else { return }
        tokenNames[key] = symbol
    }

    /// Names every contract in a line before it's written down for good (a chat reply). Waits 3 s at most: a name
    /// found later still shows on the card.
    func learnTokenNames(in text: String) async {
        let contracts = text.matches(of: /0x[0-9a-fA-F]{40}/).map { String($0.0) }
        guard contracts.contains(where: { favoriteToken($0) == nil && tokenNames[$0.lowercased()] == nil }) else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for c in contracts { await self.learnTokenName(c) } }
            group.addTask { try? await Task.sleep(for: .seconds(3)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// The real dollars and wrapped ether where the app moves money: their tickers on any other contract are a fake.
    static let genuineContracts = Set(EVMNetwork.all.map { $0.usdc.lowercased() } + Stablecoins.byNetwork.values.joined().map { $0.address.lowercased() } + [
        WrappedCoin.opStack, WrappedCoin.arbitrum, WrappedCoin.ethereum,   // WETH · Base, Arbitrum, Ethereum
        EVMDollar.ethereumUSDT,   // USDT · Ethereum
        EVMDollar.arbitrumUSDT,   // USDT · Arbitrum
    ])

    func favoriteToken(_ contract: String) -> FavoriteToken? {
        favoriteTokens.first { $0.address.lowercased() == contract.lowercased() }
    }

    /// Text for the canvas and the chat with every contract in it replaced by its token's name, and every Solana mint
    /// the app has looked up (a «$<mint>» in the chat) by its symbol; other base58 (a wallet, a signature) stays as is.
    func readable(_ text: String) -> String {
        text.replacing(/0x[0-9a-fA-F]{40}/) { tokenLabel(String($0.0)) }
            .replacing(/\b[1-9A-HJ-NP-Za-km-z]{32,44}\b/) { m in
                let mint = String(m.0)
                guard let symbol = contractLookups[mint]?.first?.symbol ?? tokenNames[mint.lowercased()] else { return mint }
                return "\(TokenLookup.suspicious(symbol, contract: mint, genuine: Self.genuineContracts) ? "⚠ " : "")\(symbol) (\(mint.prefix(4))…\(mint.suffix(4)))"
            }
    }

    /// What the chain waiting behind this card does next («… then buy AI then buy MOO»): each step's own cards but where
    /// its money starts and its approves, marked to come after this move.
    /// `of`: these steps instead of the queue (the step a confirmed chain is about to run).
    func chainSteps(of given: [String]? = nil) -> [ActivityBubble] {
        if given == nil, let kept = keptChainCards(chainQueue) { return kept.flatMap { $0 } }
        return chainCards(given ?? chainQueue, queued: given == nil).flatMap { $0 }
    }

    /// The steps of this canvas's chain that wait behind its card, or behind its step under way.
    var chainQueue: [String] {
        [taskQueue.map { ($0.canvas, $0.steps) }, chainAhead.map { ($0.canvas, $0.steps) }].compactMap { $0 }
            .first { $0.0 == canvasID }?.1 ?? []
    }

    /// The cards kept at Confirm for these steps (chainKept), when they are what's left of that chain.
    func keptChainCards(_ steps: [String]) -> [[ActivityBubble]]? {
        chainKept.flatMap { $0.canvas == canvasID ? Self.kept($0.cards, of: $0.steps, for: steps) : nil }
    }

    /// The cards kept for a chain's steps `all`, for the `steps` still to come: theirs when they are that chain's last
    /// steps in its order, nil for anything else (another chain, none left).
    nonisolated static func kept<Card>(_ cards: [Card], of all: [String], for steps: [String]) -> [Card]? {
        guard !steps.isEmpty, cards.count == all.count, all.suffix(steps.count).elementsEqual(steps) else { return nil }
        return Array(cards.suffix(steps.count))
    }

    /// Confirm was pressed on `now`: the cards of the steps after it stay as they are drawn at this moment (chainKept).
    /// A step of a chain already kept changes nothing: its cards are the ones confirmed.
    func keepChainCards(under now: WalletCommand) {
        let steps = chainQueue
        guard !steps.isEmpty, keptChainCards(steps) == nil else { return }
        chainKept = (canvasID, steps, chainCards(steps, queued: true, under: now))
    }

    /// Each step's cards. `queued`: the steps wait behind the one that waits or runs (not the step about to run itself).
    /// `under`: that step, when its card no longer waits (Confirm was just pressed).
    func chainCards(_ steps: [String], queued: Bool, under now: WalletCommand? = nil) -> [[ActivityBubble]] {
        guard !steps.isEmpty else { return [] }
        // Where the steps before bring money: a deposit there spends it, so its card draws no bridge from Solana
        // («Ethereum → Arbitrum, then Aave» drew a second bridge, Solana → Arbitrum, that never runs).
        var arrived = Set<String>()
        // And how much: a buy after «move 10 from Base to Solana» is drawn paid as the executor will pay it, and a step
        // that moves «all» of a network's dollars by the balance it will find, not today's (ChainDollars).
        var dollars = ChainDollars(usdc: { self.usdc(on: $0) }, held: { self.heldAndPrice($0, on: $1) },
                                   sendsOn: { self.savedEntry($0, network: nil)?.network.rawValue })
        // The card that waits: a move, or a transfer to a saved address (dollars sent away from its network).
        var pending: WalletCommand? {
            switch pendingAction {
            case .wallet(let c)?: c
            case .transfer(let to, let amount)?: .sendTo(name: to.name, amount: amount, network: to.network.rawValue)
            default: nil
            }
        }
        // The step whose card waits has a quote on it: what it brings is that figure, not an estimate beside it
        // («≈ 5.46» under a card that said the swap leaves ≈ 5.38). The quote stays the card's after Confirm.
        if let first = now ?? pending {
            if let to = Self.arrives(first) { arrived.insert(to) }
            dollars.count(first, quote: Self.quotedAmount(quotedGets(first)))
        }
        // Which step each is: the chat says «five steps», so the cards do too. The one a confirmed chain is about to run
        // is the step under way; the queued ones come after it.
        // A step that draws no card (a close, an alert) still counts: the numbers are the chat's «In steps».
        let progress = chainProgress
        let first = (progress?.step ?? 0) + (queued ? 1 : 0)
        return steps.enumerated().map { k, step -> [ActivityBubble] in
            guard let c = WalletCommand.parse(step) else { return [] }
            defer {
                if let to = Self.arrives(c) { arrived.insert(to) }
                dollars.count(c)
            }
            let brought = Self.spends(c).map(arrived.contains) ?? false
            let cards = later(c, brought: brought, ahead: dollars.ahead, unpriced: dollars.unpriced, paying: dollars.paying)
            return cards.map { var s = $0; s.chainStep = progress.map { "\(first + k) of \($0.of)" }; return s }
        }
    }

    /// The dollar a network's balance is kept in (`usdc(on:)`): USDC, and on Robinhood Chain USDG by either name. Not
    /// any stablecoin (isDollar): a sale into USDT adds nothing to the USDC a step after it moves, and USDG on another
    /// network is a token of its own.
    nonisolated static func isNetworkDollar(_ token: String, on place: String) -> Bool {
        token.uppercased() == "USDC" || token.uppercased() == "USDG" && place == "robinhood"
    }

    /// What the wallet holds of `token` (a ticker or a contract) on `place`, with its price in dollars where one is
    /// known: the network's own coin, else a token held there (by its contract, or the one token of that ticker:
    /// heldToken's rule). nil: none held, or the ticker is two tokens.
    func heldAndPrice(_ token: String, on place: String) -> (id: String, held: Decimal, price: Decimal?)? {
        // The network's own coin first, as heldForAll reads «all SOL»: a token that took its ticker isn't it.
        if place == "solana", token.uppercased() == "SOL", let sol = solana?.sol { return ("SOL", sol, coinPrice("SOL")) }
        if let coin = nativeHeld(token, on: place) { return (coin.1, coin.0, coinPrice(coin.1)) }
        let tokens = holdings + (solana?.tokens ?? []), stocks = robinhood?.stocks ?? [], all = Self.heldTokens(tokens, stocks: stocks)
        guard let found = all.first(where: { $0.chain == place && $0.amount > 0 && $0.contract.lowercased() == token.lowercased() })
            ?? Self.heldToken(token, place: place, among: all) else { return nil }
        let price = (place == "robinhood" ? stocks.first { $0.address.lowercased() == found.contract.lowercased() }?.price : nil)
            ?? tokens.first { $0.chain == found.chain && $0.contract.lowercased() == found.contract.lowercased() }?.price
        return (found.contract, found.amount, price)
    }

    /// What a step sells of a token: `amount`, or all that the steps before it left (nil), and never more than that.
    nonisolated static func selling(_ amount: Decimal?, held: Decimal, sold: Decimal) -> Decimal {
        let left = max(0, held - sold)
        return min(amount ?? left, left)
    }

    /// A network's dollars at the turn of a later step of a chain: what's held and what the steps before bring. `mark`:
    /// «≈ » when that is an estimate, «≥ » when a step before brings more that no price tells, nothing when no step
    /// before changes them.
    nonisolated static func dollarsAtTurn(held: Decimal?, ahead: DollarsAhead) -> (amount: Decimal?, mark: String) {
        (held.map { max(0, $0 + ahead.by) }, ahead.unpriced ? "≥ " : ahead.by != 0 || ahead.counted ? "≈ " : "")
    }

    /// What a later step moves of a network's dollars, and the mark before its figure: all that will be there (nil), or
    /// its amount, cut to what will be there and marked then. After a sale no price tells, an amount stays as asked: it
    /// may well be covered.
    nonisolated static func movingAtTurn(_ amount: Decimal?, held: Decimal?, ahead: DollarsAhead) -> (amount: Decimal?, mark: String) {
        let (have, mark) = dollarsAtTurn(held: held, ahead: ahead)
        guard let amount else { return (have, mark) }
        let moving = ahead.unpriced ? amount : min(amount, have ?? amount)
        return (moving, moving == amount ? "" : mark)
    }

    /// «≈ » before what lands, or the «≥ » its figure already has.
    nonisolated static func landsMark(_ mark: String) -> String { mark == "≥ " ? mark : "≈ " }

    /// «Step 2 of 5» for the chain on this canvas: the step whose card waits or runs, among all its steps. nil outside a chain.
    var chainProgress: (step: Int, of: Int)? {
        let left = [taskQueue.map { ($0.canvas, $0.steps.count) }, chainAhead.map { ($0.canvas, $0.steps.count) }].compactMap { $0 }
            .first { $0.0 == canvasID }?.1
        guard let left, let total = chainTotal, total > left else { return nil }
        return (total - left, total)
    }

    /// One later step of a chain as its cards (chainSteps).
    func later(_ c: WalletCommand, brought: Bool, ahead: [String: Decimal], unpriced: Set<String>, paying: [String: Decimal]) -> [ActivityBubble] {
        switch c {
        // Spread and rebalance have no route of their own: their split is planned when the money before them has landed.
        case .allocate(let asset, let share, let amount, _, _):
            return [ActivityBubble(kind: "step", label: "INTO · BEST RATES", title: amount.map { "\(Fmt.num($0)) \(asset)" } ?? "all free \(asset)",
                                   lines: ["split\twhen the money lands", "max per place\t\(Fmt.pct(share ?? 50))"], status: "then", logo: "usdc", fill: .jupiter)]
        case .rebalance(let share):
            return [ActivityBubble(kind: "step", label: "REBALANCE · BEST RATES", title: "deposits",
                                   lines: ["moves\twhen the money lands", "max per place\t\(Fmt.pct(share ?? 50))"], status: "then", logo: "usdc", fill: .jupiter)]
        // A transfer to a saved address later in a chain: one card (transferRoute draws it once it waits), so a chain
        // ending in it («move 20 from Base to Solana, then send 20 to Automation») doesn't look like a bare bridge.
        case .sendTo(let name, let amount, let net):
            // The same entry and network prepareTransfer will use when the step runs.
            let entry = savedEntry(name, network: net)
            let network = net.flatMap(AddressCheck.Network.init(rawValue:)) ?? entry?.network ?? .solana
            let ends = entry.map { AddressCheck.ends($0.address) }
            return [ActivityBubble(kind: "step", label: "SEND · \(network.title.uppercased())",
                                   title: "\(Fmt.num(amount)) USDC", lines: ["to \(entry?.name ?? name)"] + (ends.map { ["\($0.start) … \($0.end)"] } ?? []),
                                   status: "then", logo: network.logo, fill: RouteFill(rawValue: network.rawValue) ?? .check, address: entry?.address)]
        default:
            // Any other step without a route still shows, as its words: a chain never loses a step on the canvas.
            guard let drawn = route(c, ahead: ahead, unpriced: unpriced, paying: paying)?.steps else {
                return [ActivityBubble(kind: "step", label: "THEN", title: readable(c.summary), status: "then", logo: "usdc", fill: .check)]
            }
            var cards = Self.laterCards(drawn, brought: brought)
            // A later Solana buy: the dollars it spends as the steps before leave them, on its own card (its «from» card is
            // dropped): a basket of 0.4 read as paying 0.2 twice from 0.4 (design review), now 0.4 → 0.2, then 0.2 → 0.
            // Not where a step before brings dollars no price tells, or where Solana won't hold the whole buy (the rest comes
            // from elsewhere): «≈ 0.3 → 0» would say less than what pays it.
            if case .buy(_, let u?) = c, let now = usdc(on: "solana"), !cards.isEmpty, !unpriced.contains("solana"),
               case let was = max(0, now + (ahead["solana"] ?? 0)), was >= u {
                cards[0].money = [MoneyMove(place: "Solana", symbol: "USDC", was: was, after: was - u, approx: true)] + (cards[0].money ?? [])
            }
            return cards
        }
    }

    /// A later step's cards: its route without where the money starts and its approves, marked to come after this move.
    /// A card left naming only what comes out (a swap's «USDG») says what goes in too, from the «from» card that was
    /// dropped: four swaps in a row read «USDG», «USDG», «USDG», «USDG», with no word of what each sells.
    nonisolated static func laterCards(_ drawn: [ActivityBubble], brought: Bool) -> [ActivityBubble] {
        var kept = drawn.filter { !$0.label.hasPrefix("FROM") && !$0.label.hasPrefix("APPROVE")
            && !(brought && ($0.label.hasPrefix("BRIDGE") || $0.label.hasPrefix("GAS"))) }.map { var s = $0; s.status = "then"; return s }
        let from = drawn.first { $0.label.hasPrefix("FROM") }
        // Only a card that is the move itself takes the amount: a way still being compared («comparing…») isn't one.
        let names = ["SWAP", "BUY", "SELL", "TO", "INTO"]
        if let from, let first = kept.first, names.contains(where: first.label.hasPrefix), !saysAmount(first.title), !first.title.contains("→") {
            kept[0].title = "\(from.title) → \(first.title)"
            // «All» of a token later in a chain is what's there when its turn comes: the figure is today's.
            if from.lines.first?.hasPrefix("all available") == true { kept[0].lines.insert("all available when its turn comes · today's amount", at: 0) }
        }
        // A last card that says only which coin lands in this wallet, on the network the money started on, folds into
        // the first («1 USDT → USDC»): alone it was a card with a coin's name and no amount. One that lands elsewhere stays.
        if kept.count > 1, let to = kept.last, to.label.hasPrefix("TO"), !saysAmount(to.title), to.lines.allSatisfy({ $0.hasPrefix("your wallet") }),
           names.contains(where: kept[0].label.hasPrefix), from.map({ to.label == "TO" + $0.label.dropFirst(4) }) ?? true {
            kept.removeLast()
            if !kept[0].title.contains("→"), !kept[0].title.contains(to.title) { kept[0].title += " → \(to.title)" }
        }
        // Only the card that waits is quoted: «quoting…» on a later one never ended.
        for i in kept.indices where kept[i].lines == ["quoting…"] { kept[i].lines = ["quoted when its turn comes"] }
        return kept
    }

    /// The network a move delivers USDC to («solana» for Solana); nil for anything else.
    static func arrives(_ c: WalletCommand) -> String? {
        switch c {
        case .bridge(_, let to, _): to == "hyperliquid" ? nil : to
        case .intents(_, let to, _): to
        case .evmToSolana, .baseToSolana, .arbitrumToSolana, .robinhoodToSolana, .withdrawToSolana, .sellNear: "solana"
        // Out of a vault into the wallet: the balance shows it a moment after the move is through, and the step
        // after it waits for that like for a bridge («withdraw 1 then deposit 1» read the old balance).
        case .lendWithdraw("USDC", _), .kamino(deposit: false, symbol: "USDC", amount: _): "solana"
        case .solanaTo(let to, _): to
        default: nil
        }
    }

    /// The network a step spends USDC on; nil when it spends none.
    static func spends(_ c: WalletCommand) -> String? {
        switch c {
        case .aave(true, _, let n), .morpho(true, _, let n), .buyOn(let n, _, _, _): n
        case .lendDeposit, .kamino(true, _, _), .buy, .hlp(true, _), .allocate(_, _, _, _, from: "solana"), .solanaTo, .jupiterDCA: "solana"
        case .buyStock: "robinhood"
        case .intents(from: "solana", _, _): "solana"
        default: nil
        }
    }

    /// Where the USDC a move needs on `target` comes from when Solana is short (EVMNetwork.source, the executor's rule),
    /// by the balances as the steps before it in a chain leave them (`ahead`).
    func source(arrive: Decimal, target: String, ahead: [String: Decimal]) -> (net: EVMNetwork, send: Decimal)? {
        solana.flatMap { s in
            EVMNetwork.source(arrive: arrive, onSolana: s.usdc + (ahead["solana"] ?? 0), target: target,
                              held: { net in self.usdc(on: net).map { $0 + (ahead[net] ?? 0) } })
        }
    }

    /// A network's dollars as a buy or a deposit will find them: today's, or for a step of a chain what the steps before
    /// leave there (`later`: they touch them), so a sale before it pays for it and no bridge is drawn (ChainDollars).
    /// ponytail: dollars from a sale no price tells aren't counted, such a step is drawn as short of them.
    func dollars(on place: String, _ ahead: [String: Decimal]) -> (there: Decimal, later: Bool) {
        Self.dollarsThere(usdc(on: place), ahead: ahead[place])
    }

    nonisolated static func dollarsThere(_ held: Decimal?, ahead: Decimal?) -> (there: Decimal, later: Bool) {
        (max(0, (held ?? 0) + (ahead ?? 0)), ahead != nil)
    }

    func stockRoute(_ symbolOrContract: String, _ asked: Decimal, ahead: [String: Decimal] = [:]) -> MoveRoute {
        // The three ways as quoted while the card waits (quoteStock): the best names the BUY step, the others are its line.
        let ways = swapQuote.flatMap { q in q.command == .buyStock(symbol: symbolOrContract, usdc: asked) ? q.ways : nil }
        // A contract («купи 0x…»): its name and price from the favorites when it's there.
        let contract = symbolOrContract.hasPrefix("0x")
        let favorite = favoriteTokens.first { $0.address.lowercased() == symbolOrContract.lowercased() }
        let symbol = contract ? tokenSymbol(symbolOrContract) ?? "\(symbolOrContract.prefix(6))…\(symbolOrContract.suffix(4))" : symbolOrContract
        let price = contract ? favorite.flatMap { tokenInfo[$0.id]?.priceUSD } : markets["xyz:\(symbolOrContract)"]?.markPx
        // USDG already on Robinhood Chain pays first (a bridge from Base leaves it there): Solana only brings what's missing,
        // and a few cents short ($1 or 2% at most) isn't worth a bridge: the buy spends what's there (Executor.buyStock).
        let (usdg, later) = dollars(on: "robinhood", ahead)
        let fits = usdg > 0 && usdg < asked && asked - usdg <= max(1, asked / 50)
        let usdc = fits ? usdg : asked, bring = max(0, usdc - usdg)
        // Solana short: the USDC comes straight from the EVM network holding it, as Executor.ensureEVM does.
        let elsewhere = bring > 0 ? source(arrive: bring, target: "robinhood", ahead: ahead) : nil
        let robinhoodUSDG = { (delta: Decimal, approx: Bool) in [MoneyMove(place: "Robinhood", symbol: "USDG", was: usdg, after: max(0, usdg + delta), approx: approx)] }
        let from = bring == 0
            ? step("robinhood", "FROM · ROBINHOOD CHAIN", "\(Fmt.num(usdc)) USDG", fits ? "what's there · the cents short aren't worth a bridge" : later ? "there by its turn · no bridge" : "already there · no bridge", .robinhood,
                   money: robinhoodUSDG(-usdc, later))
            : elsewhere.map { e in
                step(ModuleNetwork(place: e.net.key)?.logo ?? e.net.key, "FROM · \(e.net.name.uppercased())", "≈ \(Fmt.num(e.send)) USDC",
                     "Solana has only \(Fmt.num(solana?.usdc ?? 0)) · free there: \(Fmt.num(self.usdc(on: e.net.key) ?? 0)) USDC", RouteFill(rawValue: e.net.key) ?? .relay,
                     money: moneyMove("USDC", on: e.net.key, by: -e.send, approx: true))
            }
            ?? step("sol", "FROM · SOLANA", "\(Fmt.num(bring)) USDC", (usdg > 0 ? "the rest of \(Fmt.num(usdc)) is on Robinhood · " : "")
                   + (solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""), .solana, money: moneyMove("USDC", on: "solana", by: -bring))
        // What the stock comes to: what's held of it now, and about as much more as the dollars buy at its price.
        let heldStock = robinhood?.stocks.first { $0.symbol.uppercased() == symbol.uppercased() || $0.address.lowercased() == symbolOrContract.lowercased() }?.amount ?? 0
        var buy = stockBuyStep(symbol, ways, fallback: price.map { "≈ \(Fmt.num(usdc / $0, maxFraction: 2)) \(symbol) worth ≈ \(Fmt.usd(usdc)) · 1 \(symbol) = \(tokenPrice($0))" } ?? "at the pool price")
        if let price, price > 0 { buy.money = [MoneyMove(place: "Robinhood", symbol: symbol, was: heldStock, after: heldStock + usdc / price, approx: true)] }
        return MoveRoute(title: "Buy \(symbol) · \(Fmt.num(usdc)) USDC on Robinhood Chain",
                         footer: (bring == 0 ? "Two signatures on Robinhood Chain with the USDG already there: "
                                  : elsewhere.map { "An exact approve and Relay's deposit on \($0.net.name), then two on Robinhood Chain: " } ?? "One Solana signature for the bridge, then two on Robinhood Chain: ")
                            + "an exact USDG approve and the swap the best way takes (Uniswap v4, v3 or Relay’s swap, compared in the step), which may only pay this wallet. "
                            + (contract ? "The token is taken by its contract: it must trade on Robinhood Chain with $50k+ of liquidity, and the price must sit within 5% of DexScreener's."
                                        : "The token is Robinhood's registered contract, checked on-chain, and the price must sit within Robinhood's own quote.")
                            + " Press Confirm.", steps: [
            from,
        ] + (bring == 0 ? [] : [step("relay", "BRIDGE · RELAY", elsewhere.map { "\($0.net.name) → Robinhood" } ?? "USDG → Robinhood",
                                     (elsewhere == nil ? "" : "straight, no stop on Solana · ") + "+ ETH for gas when there's none", .relay,
                                     money: robinhoodUSDG(bring, true))]) + [
            approve("≈ \(Fmt.num(usdc)) USDG", for: ways?.first?.way == "relay" ? "Relay" : ways?.first?.way == "v4" ? "Permit2, then Uniswap v4" : "Uniswap", logo: ways?.first?.way == "relay" ? "relay" : "uni",
                    .robinhood, line: ways?.first?.way == "v4" ? "exactly this · Permit2 lets Uniswap v4 take it for 30 min" : nil),
            buy,
        ], warning: contract ? "A token by its contract is anyone's coin: its price can halve in a day and nobody vouches for it. Put in only what you can lose."
                             : "Robinhood Stock Tokens give economic exposure, not the shares, and aren’t offered to US persons or in Canada, the UK and Switzerland.")
    }

    /// A token on an EVM network: bought with the USDC already there (or brought from the network `from` names), else
    /// with USDC from Solana; sold back to Solana, or for USDC that stays there (`keep`). Solana's way (Relay's swap, or
    /// Relay's bridge and the best exchange there) is chosen when it runs, by what leaves more after gas.
    func swapRoute(_ place: String, _ token: String, usdc: Decimal?, sell: Decimal?, from: String? = nil, keep: Bool = false,
                           ahead: [String: Decimal] = [:]) -> MoveRoute {
        let name = WalletCommand.placeName(place)
        let fill = RouteFill(rawValue: place) ?? .check
        let label = token.hasPrefix("0x") ? tokenSymbol(token) ?? "\(token.prefix(6))…\(token.suffix(4))" : Stablecoins.find(token, on: place)?.symbol ?? token.uppercased()
        let logo = ModuleNetwork(place: place)?.logo ?? place
        let command: WalletCommand = usdc != nil ? .buyOn(place, token: token, usdc: usdc, from: from) : .sellOn(place, token: token, amount: sell, keep: keep)
        // On the network itself, as the executor decides (Executor.buyHere): its quote says so; before it lands, the balances.
        let quoted = swapQuote.flatMap { q in q.command == command ? q.ways : nil }
        let (there, later) = dollars(on: place, ahead)
        // Solana short and the network without the USDC: it comes straight from the EVM network holding it, as Executor.buyOn
        // decides (EVMNetwork.source) — the card said «from Solana» while Base paid.
        let auto = usdc.flatMap { u in
            from == nil && routeWays[Self.wayKey(place, token)] == nil && there < u
                ? source(arrive: u, target: place, ahead: ahead)?.net.key : nil
        }
        let src = (from ?? auto).flatMap { $0 == "solana" || $0 == place ? nil : $0 }
        // A source the user named is the card's, never Solana's ways: if it can't pay, the move is refused, not swapped.
        let here = keep || ((from ?? auto) != nil && (from ?? auto) != "solana") || (usdc.map { u in quoted?.first.map { $0.way.hasPrefix("here") }
            ?? (from != "solana" && there >= u) } ?? false)
        if here {
            let gets = quoted?.first { $0.way.hasPrefix("here") }?.gets
            // The way on the network that leaves the most (Executor.bestPair): Uniswap's until the quote says otherwise.
            let venue = quoted?.first { $0.way.hasPrefix("here:") }.map { String($0.way.dropFirst(5)) } ?? "Uniswap"
            let venueLogo = Self.venueLogo(venue), venueName = Self.venueName(venue)
            let moving = usdc.map { "\(Fmt.num($0)) USDC" } ?? "\(sell.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(label)"
            let start: [ActivityBubble] = if let src {
                [step(ModuleNetwork(place: src)?.logo ?? src, "FROM · \(WalletCommand.placeName(src).uppercased())", moving,
                      self.usdc(on: src).map { "free there: \(Fmt.num($0)) USDC" } ?? "USDC there", RouteFill(rawValue: src) ?? .relay,
                      money: usdc.map { moneyMove("USDC", on: src, by: -$0) } ?? []),
                 step("relay", "BRIDGE · RELAY", "USDC → \(name)", "a few seconds · no stop on Solana", .relay,
                      money: usdc.map { moneyMove("USDC", on: place, by: $0, approx: true) } ?? [])]
            } else if let u = usdc {
                [step(logo, "FROM · \(name.uppercased())", "\(Fmt.num(u)) USDC", later ? "there by its turn · no bridge" : "already there · no bridge", fill,
                      money: later ? [] : moneyMove("USDC", on: place, by: -u))]
            } else {
                [step(logo, "FROM · \(name.uppercased())", moving, usdc == nil ? "on \(name)" : "already there · no bridge", fill,
                      money: moneyMove(label, on: place, by: sell.map { -$0 }))]
            }
            let footer = (src.map { "First Relay moves the USDC from \(WalletCommand.placeName($0)) to \(name): an exact approve and its deposit. Then two" } ?? "Two")
                + " \(name) transactions: an exact approve and the swap on \(venueName), which may only pay this wallet"
                + (usdc == nil ? ". The USDC stays on \(name)." : ".") + " Press Confirm."
            if let usdc {
                return MoveRoute(title: "Buy \(label) · \(Fmt.num(usdc)) USDC on \(name)", footer: footer, steps: start + [
                    approve("\(Fmt.num(usdc)) USDC", for: venueName, logo: venueLogo, fill, line: src == nil ? nil : "what arrives · only \(venueName) may take it"),
                    step(logo, "BUY · \(venueName.uppercased()) ON \(name.uppercased())", label, gets.map { "≈ \($0)" } ?? "at the best price there", fill,
                         money: Self.quotedAmount(gets).map { tokenMove(label, on: place, by: $0) } ?? []),
                ], warning: token.hasPrefix("0x") ? "A token by its contract is anyone’s coin: its price can halve in a day and nobody vouches for it. Put in only what you can lose." : nil)
            }
            return MoveRoute(title: "Sell \(amountOrAll(sell, label, on: place)) on \(name) → USDC on \(name)", footer: footer, steps: start + [
                approve(moving, for: venueName, logo: venueLogo, fill),
                step("usdc", "TO · USDC ON \(name.uppercased())", gets.map { "≈ \($0)" } ?? "USDC", "stays on \(name) · your own address ✓", fill,
                     money: Self.quotedAmount(gets).map { moneyMove("USDC", on: place, by: $0, approx: true) } ?? []),
            ])
        }
        // The exchange the bridge's way ends on, as quoted (Executor.swapQuotes «bridge:KyberSwap»): Uniswap or KyberSwap.
        let bridgeVenue = quoted?.first { $0.way.hasPrefix("bridge:") }.map { Self.venueName(String($0.way.dropFirst(7))) }
        let exchange = bridgeVenue ?? "the best exchange"
        // The way picked in the step's details, else the one that leaves more now (quoted while the card waits).
        let way = switch routeWays[Self.wayKey(place, token)] {
        case "relay": step("relay", "RELAY SWAP", "one step", usdc != nil ? "Relay swaps on the way · one Solana signature" : "Relay swaps it back to USDC on Solana", .relay)
        case "bridge": step("relay", "RELAY + \((bridgeVenue ?? "exchange").uppercased())", usdc != nil ? "bridge, then \(exchange)" : "\(exchange), then bridge",
                            usdc != nil ? "USDC to \(name), then \(exchange) with an exact approve" : "\(exchange) on \(name), then Relay's bridge to Solana", .relay)
        default: bestWay(quoted)
        }
        // The bridge's way approves exactly what it swaps: shown once that's the way (picked, or leaving more now).
        let viaBridge = (routeWays[Self.wayKey(place, token)] ?? quoted?.first?.way)?.hasPrefix("bridge") == true
        let footer = (usdc != nil ? "Relay’s swap, or Relay’s bridge and then Uniswap or KyberSwap: whichever leaves more, paying only this wallet. "
                                  : "Relay’s swap, or Uniswap or KyberSwap and then Relay’s bridge: whichever leaves more, paying only this wallet. ")
            + (token.hasPrefix("0x") ? "A token by its contract must trade on \(name) with $50k+ of liquidity. " : "The ticker is taken from Uniswap’s token list, its contract checked on-chain. ")
            + "Press Confirm."
        if let usdc {
            return MoveRoute(title: "Buy \(label) · \(Fmt.num(usdc)) USDC on \(name)", footer: footer, steps: [
                step("sol", "FROM · SOLANA", "\(Fmt.num(usdc)) USDC", solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? "", .solana,
                     money: moneyMove("USDC", on: "solana", by: -usdc)),
                way,
            ] + (viaBridge ? [approve("≈ \(Fmt.num(usdc)) USDC", for: exchange, logo: bridgeVenue.map(Self.venueLogo) ?? "uni", fill,
                                      line: "exactly what arrives · only \(exchange) may take it")] : []) + [
                step(logo, "BUY · ON \(name.uppercased())", label, quotedGets(command).map { "≈ \($0) arrives" } ?? "at the best price found", fill,
                     money: Self.quotedAmount(quotedGets(command)).map { tokenMove(label, on: place, by: $0) } ?? []),
            ], warning: token.hasPrefix("0x") ? "A token by its contract is anyone’s coin: its price can halve in a day and nobody vouches for it. Put in only what you can lose." : nil)
        }
        return MoveRoute(title: "Sell \(amountOrAll(sell, label, on: place)) on \(name) → Solana", footer: footer, steps: [
            step(logo, "FROM · \(name.uppercased())", "\(sell.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(label)", "\(EVMNetwork.named(place)?.gasCoin ?? "ETH") for gas comes along when there’s none", fill,
                 money: moneyMove(label, on: place, by: sell.map { -$0 })),
        ] + (viaBridge ? [approve("\(sell.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(label)", for: exchange, logo: bridgeVenue.map(Self.venueLogo) ?? "uni", fill)] : []) + [
            way,
            step("sol", "TO · SOLANA", "USDC", quotedGets(command).map { "≈ \($0) · your wallet" } ?? "your wallet", .solana,
                 money: Self.quotedAmount(quotedGets(command)).map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
        ])
    }

    /// The amount a quote says arrives: «2.41 AERO», «1,234.5 USDC · 0.3% impact» → 2.41, 1234.5. Our own quotes'
    /// wording (Executor.swapQuotes), never the user's.
    static func quotedAmount(_ gets: String?) -> Decimal? {
        guard let m = gets?.firstMatch(of: /\d[\d,]*(?:\.\d+)?/) else { return nil }
        return Decimal(string: String(m.0).replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A token bought on `place`: what's held of it now (0 when none) and that plus what arrives, «≈».
    func tokenMove(_ symbol: String, on place: String, by delta: Decimal) -> [MoneyMove] {
        let was = heldForAll(symbol, fill: RouteFill(rawValue: place) ?? .check, label: "· " + WalletCommand.placeName(place).uppercased())?.0 ?? 0
        return [MoneyMove(place: WalletCommand.placeName(place), symbol: symbol, was: was, after: was + delta, approx: true)]
    }

    /// A spot order on Hyperliquid: the spot USDC (topped up from perp when short), the IOC order within 1% of the mid, what lands.
    func hlSpotRoute(_ symbol: String, usdc: Decimal?, sell: Decimal?) -> MoveRoute {
        let logo = TokenLogo.name(forAsset: symbol) ?? "hyperliquid"
        if let usdc {
            return MoveRoute(title: "Buy \(symbol) · \(Fmt.num(usdc)) USDC on Hyperliquid spot",
                             footer: "One spot order on Hyperliquid's book, IOC within 1% of the mid, less Hyperliquid's \(Fmt.pct(RiskCalc.spotTakerFee * 100)) fee. The spot USDC comes from your perp balance first when short (one more signature of yours). The exchange takes orders from 10 USDC. Press Confirm.",
                             steps: [step("hyperliquid", "FROM · HYPERLIQUID", "\(Fmt.num(usdc)) USDC", "spot balance · perp tops it up when short", .hyperliquid),
                                     step(logo, "BUY · SPOT ORDER", symbol,
                                          quotedGets(.hlSpotBuy(symbol: symbol, usdc: usdc)).map { "≈ \($0) · at most 1% over the mid" } ?? "IOC · at most 1% over the mid", .hyperliquid),
                                     step(logo, "TO · SPOT BALANCE", symbol, "on Hyperliquid, yours ✓", .hyperliquid,
                                          money: Self.quotedAmount(quotedGets(.hlSpotBuy(symbol: symbol, usdc: usdc))).map { tokenMove(symbol, on: "hyperliquid", by: $0) } ?? [])])
        }
        return MoveRoute(title: "Sell \(amountOrAll(sell, symbol, on: "hyperliquid")) on Hyperliquid spot",
                         footer: "One spot order on Hyperliquid's book, IOC within 1% of the mid. The USDC lands on your spot balance, less Hyperliquid's \(Fmt.pct(RiskCalc.spotTakerFee * 100)) and ihatecrypto's \(Fmt.pct(RiskCalc.builderFee * 100)). The exchange takes orders from 10 USDC. Press Confirm.",
                         steps: [step(logo, "FROM · SPOT BALANCE", "\(sell.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(symbol)", "on Hyperliquid", .hyperliquid,
                                      money: moneyMove(symbol, on: "hyperliquid", by: sell.map { -$0 })),
                                 step(logo, "SELL · SPOT ORDER", "→ USDC",
                                      quotedGets(.hlSpotSell(symbol: symbol, amount: sell)).map { "≈ \($0) · at most 1% under the mid" } ?? "IOC · at most 1% under the mid", .hyperliquid),
                                 step("usdc", "TO · SPOT USDC", "USDC", "on Hyperliquid, yours ✓", .hyperliquid)])
    }

    /// One approval set to zero: the token, who may spend it now, and that nothing is spent.
    func revokeRoute(_ place: String, _ token: String, _ spender: String, _ permit2: Bool) -> MoveRoute {
        let name = WalletCommand.placeName(place), fill = RouteFill(rawValue: place) ?? .check
        let symbol = tokenSymbol(token) ?? "\(token.prefix(6))…\(token.suffix(4))"
        let who = EVMNetwork.named(place).flatMap { Executor.spenderName(spender, chainId: $0.rpc.chainId) } ?? "\(spender.prefix(6))…\(spender.suffix(4))"
        return MoveRoute(title: "Revoke \(who)'s approval of \(symbol) on \(name)",
                         footer: "One \(name) transaction: \(permit2 ? "Permit2's own approve" : "the token's approve") set to zero for \(spender). Nothing is spent and nobody gains a right, only the gas is paid. Press Confirm.",
                         steps: [step(ModuleNetwork(place: place)?.logo ?? place, "TOKEN · \(name.uppercased())", symbol, permit2 ? "through Permit2" : "its own approve", fill),
                                 step("shield", "REVOKE · TO ZERO", who, "\(spender.prefix(6))…\(spender.suffix(4)) can't spend it after", .check)])
    }

    /// «Sweep dust»: the tokens that go, a step each (eight at most, then how many more), each sold for USDC on its own network.
    func dustRoute(_ under: Decimal?) -> MoveRoute {
        let dust = dustTokens(under: under)
        let total = dust.reduce(Decimal(0)) { $0 + $1.usd }
        var steps = dust.prefix(8).map { d in
            step(ModuleNetwork(place: d.chain)?.logo ?? d.chain, "SELL · \(WalletCommand.placeName(d.chain).uppercased())", d.symbol,
                 "≈ \(Fmt.usd(d.usd)) → USDC there", RouteFill(rawValue: d.chain) ?? .check,
                 money: moneyMove("USDC", on: d.chain, by: d.usd, approx: true))
        }
        if dust.count > 8 { steps.append(step("usdc", "AND \(dust.count - 8) MORE", "\(dust.count - 8) tokens", "the same way", .check)) }
        return MoveRoute(title: "Sweep \(dust.count) token\(dust.count == 1 ? "" : "s") ≈ \(Fmt.usd(total)) into USDC",
                         footer: "Each verified token worth $0.20 to \(Fmt.usd(under ?? 5)) on Base, Arbitrum and Polygon: quoted on Uniswap first and sold for USDC on its own network with an exact approve, only when the gas takes less than half of it — the rest stays, said by name. Press Confirm.",
                         steps: steps)
    }

    /// A token as a route card names it: its symbol, or a contract nobody listed by its ends.
    func routeTokenName(_ t: String) -> String { t.hasPrefix("0x") ? tokenSymbol(t) ?? "\(t.prefix(6))…\(t.suffix(4))" : t.uppercased() }

    /// One token for another on an EVM network, straight on Uniswap: what goes in (approved exactly, or the network's coin
    /// itself), the swap with the version and what comes out once quoted (Executor.pairQuote), paying only this wallet.
    func pairRoute(_ place: String, _ from: String, _ to: String, _ amount: Decimal?) -> MoveRoute {
        let name = WalletCommand.placeName(place)
        let fill = RouteFill(rawValue: place) ?? .check
        let logo = ModuleNetwork(place: place)?.logo ?? place
        let gets = quotedGets(.swapOn(place, from: from, to: to, amount: amount)).map { "≈ \($0)" }
        func short(_ t: String) -> String { t.count >= 32 ? spotAssets[t]?.symbol ?? "\(t.prefix(4))…\(t.suffix(4))" : t.uppercased() }
        if place == "solana" {
            // Jupiter's best route, simulated before signing: at least its minimum must land in this wallet.
            let moving = amountOrAll(amount, short(from), on: "solana")
            return MoveRoute(title: "Swap \(moving) → \(short(to)) on Solana",
                             footer: "One swap on Solana through Jupiter's best route, no USDC in the middle: simulated before signing, and at least Jupiter's minimum must arrive in this wallet. SOL keeps 0.01 for fees. Press Confirm.",
                             steps: [step("sol", "FROM · SOLANA", moving, amount == nil ? "all available · your wallet" : "your wallet", .solana,
                                          money: moneyMove(short(from), on: "solana", by: amount.map { -$0 })),
                                     step("jup", "SWAP · JUPITER", short(to), gets ?? "Jupiter's best route", .jupiter),
                                     step("sol", "TO · SOLANA", short(to), "your wallet ✓", .solana,
                                          money: Self.quotedAmount(gets).map { tokenMove(short(to), on: "solana", by: $0) } ?? [])])
        }
        if place == "near" {
            // NEAR Intents on NEAR itself: NEAR (as wNEAR) to 1Click's deposit account, the other token back to this one.
            let moving = "\(amount.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(from.uppercased())"
            return MoveRoute(title: "Swap \(moving) → \(to.uppercased()) on NEAR",
                             footer: "One deposit to the 1Click address NEAR Intents binds to this quote — checked with 1Click before signing — and \(to.uppercased()) comes back to your own NEAR account, and a refund goes there too. Press Confirm.",
                             steps: [step("near", "FROM · NEAR", moving, "your NEAR account", .near,
                                          money: from.uppercased() == "NEAR" ? nearMove(by: -(amount ?? near)) : []),
                                     step("near", "SWAP · NEAR INTENTS", to.uppercased(), gets ?? "quoting…", .near),
                                     step("near", "TO · NEAR", to.uppercased(), "your NEAR account ✓", .near,
                                          money: to.uppercased() == "NEAR" ? Self.quotedAmount(gets).map { nearMove(by: $0, approx: true) } ?? [] : [])])
        }
        if place == "hyperliquid" {
            // Its book trades against USDC: a sale, then a buy with what it fetched.
            let moving = amountOrAll(amount, from.uppercased(), on: "hyperliquid")
            return MoveRoute(title: "Swap \(moving) → \(to.uppercased()) on Hyperliquid spot",
                             footer: "Two spot orders on Hyperliquid's book, each IOC within 1% of the mid: \(from.uppercased()) sold for USDC, that USDC buys \(to.uppercased()). The book takes orders from 10 USDC. Press Confirm.",
                             steps: [step("hyperliquid", "FROM · SPOT BALANCE", moving, amount == nil ? "all available · on Hyperliquid" : "on Hyperliquid", .hyperliquid,
                                          money: moneyMove(from.uppercased(), on: "hyperliquid", by: amount.map { -$0 })),
                                     step("hyperliquid", "SELL · SPOT ORDER", "→ USDC", "IOC · at most 1% under the mid", .hyperliquid),
                                     step("hyperliquid", "BUY · SPOT ORDER", to.uppercased(), gets.map { "\($0) · at the mids" } ?? "IOC · at most 1% over the mid", .hyperliquid,
                                          money: Self.quotedAmount(gets).map { tokenMove(to.uppercased(), on: "hyperliquid", by: $0) } ?? [])])
        }
        if place == "tempo" {
            // Dollars for dollars on Tempo's own exchange: an exact approve, the swap, fees out of the USDC.
            let quoted = swapQuote.flatMap { q in q.command == .swapOn(place, from: from, to: to, amount: amount) ? q.ways : nil }
            // Where Tempo's exchange has no liquidity for the pair (USDT0), Relay's swap on Tempo is the way the quote found.
            let relay = quoted?.first?.way == "Relay's swap", via = relay ? "Relay" : "Tempo's exchange"
            let moving = amountOrAll(amount, from.uppercased() == "PATHUSD" ? "pathUSD" : Stablecoins.find(from, on: place)?.symbol ?? from.uppercased(), on: place)
            return MoveRoute(title: "Swap \(moving) → \(to.uppercased() == "PATHUSD" ? "pathUSD" : to.uppercased()) on Tempo",
                             footer: "An exact approve to \(relay ? "Relay's swap on Tempo" : "Tempo's own exchange"), then the swap at no less than \(relay ? "Relay's checked quote" : "0.1% under its quote"), paying only this wallet. "
                                + "Tempo's fees come out of the USDC, a tenth of a cent each. Press Confirm.",
                             steps: [step(logo, "FROM · TEMPO", moving, amount == nil ? "all available · on Tempo" : "on Tempo", fill,
                                          money: moneyMove(from.uppercased() == "PATHUSD" ? "pathUSD" : Stablecoins.find(from, on: place)?.symbol ?? from.uppercased(), on: place, by: amount.map { -$0 })),
                                     approve(moving, for: via, logo: relay ? "relay" : logo, fill),
                                     step(relay ? "relay" : logo, relay ? "SWAP · RELAY ON TEMPO" : "SWAP · TEMPO'S EXCHANGE", to.uppercased() == "PATHUSD" ? "pathUSD" : to.uppercased(),
                                          quoted.map { $0.first.map { "≈ \($0.gets)" } ?? "no liquidity now · asked again every 30 s" } ?? "quoting…", fill,
                                          money: Self.quotedAmount(quoted?.first?.gets).map { tokenMove(to.uppercased() == "PATHUSD" ? "pathUSD" : to.uppercased(), on: place, by: $0) } ?? [])])
        }
        let coin = EVMNetwork.named(place)?.gasCoin ?? "ETH"
        let coinIn = from.uppercased() == coin, coinOut = to.uppercased() == coin
        let quoted = swapQuote.flatMap { q in q.command == .swapOn(place, from: from, to: to, amount: amount) ? q.ways.first : nil }
        // A token amount as written: 0.0001 ETH read «0 ETH» at two places.
        // All of the network's own coin is its balance less the gas the executor keeps back, which the card can't
        // know: «≈», and the line says the fees stay.
        let held = amountOrAll(amount, routeTokenName(from), on: place)
        let moving = coinIn && amount == nil && !held.hasPrefix("all ") ? "≈ " + held : held
        var steps = [step(logo, "FROM · \(name.uppercased())", moving, (amount == nil ? "all available · " : "") + (coinIn ? "your \(coin) · its fees stay" : "on \(name)"), fill,
                          money: moneyMove(routeTokenName(from), on: place, by: amount.map { -$0 }))]
        // The way that leaves the most (Executor.bestPair): Uniswap's until the quote says otherwise.
        let way = quoted?.way ?? "Uniswap"
        if !coinIn { steps.append(approve(moving, for: Self.venueName(way), logo: Self.venueLogo(way), fill)) }
        // The network's logo with the way's badge, as a buy there.
        steps.append(step(logo, "SWAP · \(Self.venueName(way).uppercased())", routeTokenName(to),
                          quoted.map { "≈ \($0.gets)" } ?? "the best of Uniswap, Relay and KyberSwap", fill,
                          money: Self.quotedAmount(quoted?.gets).map { tokenMove(routeTokenName(to), on: place, by: $0) } ?? []))
        let footer = "One swap on \(name), no USDC in the middle: the best of Uniswap, Relay and KyberSwap after gas, paying only this wallet."
            + (coinIn ? " \(coin) goes in as itself into a v4 pool of it, else wrapped into W\(coin) first (one more transaction)." : " An exact approve first.")
            + (coinOut ? " \(coin) comes out as itself, or is unwrapped after." : "") + " Press Confirm."
        return MoveRoute(title: "Swap \(moving) → \(routeTokenName(to)) on \(name)", footer: footer, steps: steps,
                         warning: to.hasPrefix("0x") ? "A token by its contract is anyone’s coin: its price can halve in a day and nobody vouches for it. Put in only what you can lose." : nil)
    }

    /// A token on one network for one on another through Relay: what goes out, an exact approve for a token on an EVM
    /// network, Relay's swap across with what arrives once quoted (Executor.crossQuoteText), and the wallet's own address
    /// where it lands.
    func crossRoute(_ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal?) -> MoveRoute {
        let fromName = WalletCommand.placeName(from), toName = WalletCommand.placeName(to)
        func fill(_ p: String) -> RouteFill { RouteFill(rawValue: p) ?? .check }
        func logo(_ p: String) -> String { ModuleNetwork(place: p)?.logo ?? p }
        let coinIn = a.uppercased() == (from == "solana" ? "SOL" : EVMNetwork.named(from)?.gasCoin ?? "ETH")
        let quote = swapQuote.flatMap { $0.command == .crossSwap(from: a, on: from, to: b, at: to, amount: amount) ? $0.ways : nil }
        let moving = "\(amount.map { Fmt.num($0, maxFraction: 8) } ?? "all") \(routeTokenName(a))"
        // What leaves the one side and lands on the other, once quoted.
        let crossOut = from == "near" && a.uppercased() == "NEAR" ? nearMove(by: -(amount ?? near)) : moneyMove(routeTokenName(a), on: from, by: amount.map { -$0 })
        let lands = Self.quotedAmount(quote?.first?.gets)
        let crossIn = lands.map { x in to == "near" && b.uppercased() == "NEAR" ? nearMove(by: x, approx: true) : tokenMove(routeTokenName(b), on: to, by: x) } ?? []
        // NEAR on a side, or a pair only 1Click quotes: one deposit to the address NEAR Intents binds to the quote.
        if from == "near" || to == "near" || quote?.first?.way.hasPrefix("NEAR Intents") == true {
            return MoveRoute(title: "Swap \(moving) on \(fromName) → \(routeTokenName(b)) on \(toName)",
                             footer: "One deposit on \(fromName) to the 1Click address NEAR Intents binds to this quote — checked with 1Click before signing, and that address needs \(Presence.name) the first time — and \(routeTokenName(b)) comes to your own address on \(toName), and a refund comes back to \(fromName). Press Confirm.",
                             steps: [step(logo(from), "FROM · \(fromName.uppercased())", moving, "your own address there", fill(from), money: crossOut),
                                     step("near", "SWAP ACROSS · NEAR INTENTS", routeTokenName(b),
                                          quote.map { $0.first.map { "≈ \($0.gets) · \($0.way)" } ?? "no quote now · asked again every 30 s" } ?? "quoting…", .near),
                                     step(logo(to), "TO · \(toName.uppercased())", routeTokenName(b), "your own address there", fill(to), money: crossIn)])
        }
        var steps = [step(logo(from), "FROM · \(fromName.uppercased())", moving, coinIn ? "your \(routeTokenName(a)) · its fees stay" : "on \(fromName)", fill(from), money: crossOut)]
        if from != "solana", !coinIn { steps.append(approve(moving, for: "Relay", logo: "relay", fill(from))) }
        steps.append(step("relay", "SWAP ACROSS · RELAY", routeTokenName(b),
                          quote.map { $0.first.map { "≈ \($0.gets) · \($0.way)" } ?? "no quote now · asked again every 30 s" } ?? "quoting…", .relay))
        steps.append(step(logo(to), "TO · \(toName.uppercased())", routeTokenName(b), "your own address there", fill(to), money: crossIn))
        let footer = "One signature on \(fromName): Relay's solver swaps on the way and pays \(routeTokenName(b)) to your own address on \(toName), usually within seconds. "
            + "If more than 3% (or 15 cents) of the value would be lost, nothing is signed."
            + (from != "solana" && coinIn ? " The \(routeTokenName(a)) goes to Relay's depository: that address needs \(Presence.name) the first time." : "")
            + (from != "solana" && !coinIn ? " An exact approve to Relay comes first, in the same transaction where the network allows." : "")
            + " Press Confirm."
        return MoveRoute(title: "Swap \(moving) on \(fromName) → \(routeTokenName(b)) on \(toName)", footer: footer, steps: steps)
    }

    /// A private swap: one deposit to the 1Click address bound to the quote, refused unless 1Click holds it as
    /// confidential, and what arrives at this wallet's own address on the other side. On chain the two can't be matched.
    func privateSwapRoute(_ command: WalletCommand, _ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal) -> MoveRoute {
        let fromName = WalletCommand.placeName(from), toName = WalletCommand.placeName(to)
        func fill(_ p: String) -> RouteFill { RouteFill(rawValue: p) ?? .check }
        func logo(_ p: String) -> String { ModuleNetwork(place: p)?.logo ?? p }
        let quote = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        let moving = "\(Fmt.num(amount, maxFraction: 8)) \(routeTokenName(a))"
        let out = from == "near" && a.uppercased() == "NEAR" ? nearMove(by: -amount) : moneyMove(routeTokenName(a), on: from, by: -amount)
        let lands = Self.quotedAmount(quote?.first?.gets)
        let into = lands.map { x in to == "near" && b.uppercased() == "NEAR" ? nearMove(by: x, approx: true) : tokenMove(routeTokenName(b), on: to, by: x) } ?? []
        return MoveRoute(title: "Swap \(moving) privately → \(routeTokenName(b))\(from == to ? "" : " on \(toName)")",
                         footer: "Through NEAR Intents' Confidential Intents: one deposit on \(fromName) to the 1Click address bound to this quote, checked with 1Click before signing and refused unless 1Click holds it as private. That address needs \(Presence.name) the first time. \(routeTokenName(b)) comes to your own address on \(toName), and on chain the deposit and the payout can't be matched. A refund comes back to \(fromName). Press Confirm.",
                         steps: [step(logo(from), "FROM · \(fromName.uppercased())", moving, "your own address there", fill(from), money: out),
                                 step("near", "PRIVATE SWAP · CONFIDENTIAL INTENTS", routeTokenName(b),
                                      quote.map { $0.first.map { "≈ \($0.gets)" } ?? "no quote now · asked again every 30 s" } ?? "quoting…", .near),
                                 step(logo(to), "TO · \(toName.uppercased())", routeTokenName(b), "your own address there", fill(to), money: into)])
    }

    /// A limit order: the deposit from this wallet's own address, the order resting privately with 1Click at its price (the
    /// market now beside it, once quoted), and where what it buys or brings lands when it fills. Nothing arrives at once.
    func limitRoute(_ command: WalletCommand, sell: Bool, coin: String, on: String, price: Decimal, amount: Decimal, usdcOn: String, days: Int?) -> MoveRoute {
        let from = sell ? on : usdcOn, to = sell ? usdcOn : on
        let fromName = WalletCommand.placeName(from), toName = WalletCommand.placeName(to)
        func logo(_ p: String) -> String { ModuleNetwork(place: p)?.logo ?? p }
        func fill(_ p: String) -> RouteFill { RouteFill(rawValue: p) ?? .check }
        let paid = sell ? coin : "USDC"
        let out = from == "near" && paid == "NEAR" ? nearMove(by: -amount) : moneyMove(paid, on: from, by: -amount)
        let coins = sell ? amount : amount * Executor.limitBuyHeadroom / price
        let market = swapQuote.flatMap { $0.command == command ? $0.ways.first?.gets : nil }
        let until = Date().addingTimeInterval(TimeInterval((days ?? 7) * 86_400)).formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).day().month(.abbreviated))
        let p = Fmt.usd(price)
        let title = sell ? "Sell \(Fmt.num(amount, maxFraction: 8)) \(coin) at \(p) or more" : "Buy ≈ \(Fmt.num(coins, maxFraction: 6)) \(coin) at \(p) or less"
        return MoveRoute(title: title + " · limit",
                         footer: "Checked with 1Click before signing. It fills by itself, in parts too, with no signature then. Fees: 1Click ≈ 0.2% and ours 0.05%. «cancel limit orders» brings back what hasn't filled. The deposit address needs \(Presence.name) the first time.",
                         steps: [step(logo(from), "FROM · \(fromName.uppercased())", "\(Fmt.num(amount, maxFraction: 8)) \(paid)", "your own address", fill(from), money: out),
                                 step("near", "LIMIT ORDER · PRIVATE", "\(sell ? "Sell" : "Buy") \(coin) at \(p)",
                                      (market ?? "market: quoting") + " · until \(until)", .near),
                                 step(logo(to), "TO · \(toName.uppercased())", sell ? "≈ \(Fmt.num(amount * price, maxFraction: 2)) USDC" : "≈ \(Fmt.num(coins, maxFraction: 6)) \(coin)",
                                      "when it fills", fill(to))])
    }

    /// A limit order on Jupiter: the money into the wallet's own order account on Solana, and what it brings when the pool
    /// rate gets there.
    func jupiterLimitRoute(_ command: WalletCommand, sell: Bool, asset: SpotAsset, price: Decimal, amount: Decimal, days: Int?) -> MoveRoute {
        let name = asset.symbol, p = Fmt.usd(price)
        let coins = sell ? amount : amount / price
        let paid = sell ? name : "USDC"
        let market = swapQuote.flatMap { $0.command == command ? $0.ways.first?.gets : nil }
        let until = Date().addingTimeInterval(TimeInterval((days ?? 7) * 86_400)).formatted(Date.FormatStyle(locale: Locale(identifier: "en_US")).day().month(.abbreviated))
        let title = sell ? "Sell \(Fmt.num(amount, maxFraction: 9)) \(name) at \(p) or more" : "Buy ≈ \(Fmt.num(coins, maxFraction: 6)) \(name) at \(p) or less"
        return MoveRoute(title: title + " · Jupiter limit",
                         footer: "Read back from Jupiter's transaction and simulated before \(Presence.name). The order is an account of yours on Solana, seen by all: it fills whole by itself, Jupiter keeping 0.1% of what it brings. ≈ 0.004 SOL of rent waits in it and comes back when it fills or is cancelled. «cancel limit orders» closes it.",
                         steps: [step(TokenLogo.name(forAsset: paid) ?? "usdc", "FROM · SOLANA", "\(Fmt.num(amount, maxFraction: 9)) \(paid)", "your wallet", .solana,
                                      money: moneyMove(paid, on: "solana", by: -amount)),
                                 step("jup", "LIMIT ORDER · JUPITER", "\(sell ? "Sell" : "Buy") \(name) at \(p)", (market ?? "market: quoting") + " · until \(until)", .jupiter),
                                 step(TokenLogo.name(forAsset: sell ? "USDC" : name) ?? "jup", "TO · SOLANA",
                                      sell ? "≈ \(Fmt.num(amount * price, maxFraction: 2)) USDC" : "≈ \(Fmt.num(coins, maxFraction: 6)) \(name)", "when it fills, less 0.1%", .solana)])
    }

    /// Canceling limit orders: matching stops, what filled is paid out, the rest comes back. Nothing is signed.
    func limitCancelRoute(_ coin: String?) -> MoveRoute {
        let id = coin.flatMap { $0.hasPrefix("id:") ? String($0.dropFirst(3)) : nil }
        let open = (limitOrderList ?? []).filter { o in id.map { o.id == $0 } ?? (coin == nil || o.coin.uppercased() == coin?.uppercased()
            || (coin?.uppercased() == "BTC" && o.coin == "cbBTC")) }
        let coin = id == nil ? coin : open.first?.coin
        let what = open.isEmpty ? (coin.map { "\($0) orders" } ?? "all open orders") : open.map { "\($0.sell ? "sell" : "buy") \($0.coin) at \(Fmt.usd($0.price))" }.joined(separator: " · ")
        return MoveRoute(title: "Cancel limit orders" + (coin.map { " · \($0)" } ?? ""),
                         footer: open.contains { $0.venue == "Jupiter" }
                            ? "Jupiter's orders close by a transaction of yours (\(Presence.name)): what they hold and their rent come back now. 1Click's stop matching: the rest comes back in a few minutes, a last slice can still fill. Press Confirm."
                            : "1Click stops matching: what filled is paid out, the rest comes back to the address it came from in a few minutes. A last slice can still fill. Nothing is signed. Press Confirm.",
                         steps: [step(open.allSatisfy { $0.venue == "Jupiter" } && !open.isEmpty ? "jup" : "near",
                                      open.isEmpty ? "CANCEL" : open.allSatisfy { $0.venue == "Jupiter" } ? "CANCEL · JUPITER"
                                        : open.contains { $0.venue == "Jupiter" } ? "CANCEL · JUPITER + NEAR INTENTS" : "CANCEL · NEAR INTENTS", coin.map { "\($0) limit orders" } ?? "Limit orders", what,
                                      open.allSatisfy { $0.venue == "Jupiter" } && !open.isEmpty ? .jupiter : .near),
                                 step("near", "BACK · YOUR OWN ADDRESS", "What hasn't filled", "where it came from", .check)])
    }

    /// A coin to a saved address on a network only NEAR Intents reaches: the USDC it costs and where from (once quoted),
    /// 1Click's swap for exactly that much, and the saved address.
    /// The agent wallet on NEAR Intents: the rules the owner's NEAR key signs, money into it, or money out by its rules.
    func agentRoute(_ command: WalletCommand) -> MoveRoute {
        let a = agentWallet, rules = a.map { "at most $\(Fmt.num($0.dailyUSD)) a day · your own and saved addresses only" } ?? "no agent wallet yet"
        switch command {
        case .agentCreate(let daily):
            return MoveRoute(title: "Create an agent wallet · $\(Fmt.num(daily)) a day",
                             footer: "NEAR Intents' Agent API keeps the agent wallet. Your NEAR key signs its rules on this Mac (\(Presence.name)). Tasks then spend from it without your key, and NEAR Intents refuses anything the rules don't allow. Press Confirm.",
                             steps: [step("near", "OWNER · YOUR NEAR KEY", "Signs the rules", "NEP-366, sent on chain by NEAR Intents", .near),
                                     step("near", "RULES", "$\(Fmt.num(daily)) a day", "USDC only · to your own and saved addresses", .check),
                                     step("near", "GRANT · THIS MAC", "Acts within them", "30 days · NEP-413, revocable", .check)])
        case .agentFund(let usdc):
            return MoveRoute(title: "Fund the agent wallet with \(Fmt.num(usdc)) USDC",
                             footer: "The USDC goes from Solana to the deposit address the Agent API gives — 1Click's, checked to be bound to the agent wallet's own account before anything is sent. Press Confirm.",
                             steps: [step("sol", "FROM · SOLANA", "\(Fmt.num(usdc)) USDC", "your wallet", .solana, money: moneyMove("USDC", on: "solana", by: -usdc)),
                                     step("near", "TO · AGENT WALLET", "\(Fmt.num(usdc)) USDC", rules, .near)])
        case .agentSend(let usdc, let name):
            return MoveRoute(title: "Agent wallet: send \(Fmt.num(usdc)) USDC to \(name)",
                             footer: "The agent wallet sends it by its own grant, without your key: NEAR Intents checks it against the rules you signed (\(rules)) and refuses what they don't allow. Press Confirm.",
                             steps: [step("near", "FROM · AGENT WALLET", "\(Fmt.num(usdc)) USDC", rules, .near),
                                     step("near", "RULES CHECKED BY", "NEAR Intents", "not by this app", .check),
                                     (try? agentPayee(name)).map { p in
                                         step(p.chain == "sol" ? "sol" : "base", "TO · \(p.label?.uppercased() ?? "SAVED ADDRESS")", p.name,
                                              "\(AddressCheck.ends(p.address).start) … \(AddressCheck.ends(p.address).end) · \(p.chain == "sol" ? "Solana" : "Base")", .check, address: p.address)
                                     } ?? step("usdc", "TO", name, "not a saved Solana or Base address", .check)])
        default:
            let on = { if case .agentFreeze(let on) = command { return on }; return true }()
            return MoveRoute(title: on ? "Freeze the agent wallet" : "Unfreeze the agent wallet",
                             footer: (on ? "Nothing moves from the agent wallet until you unfreeze it." : "The agent wallet acts again, within its rules.") + " Your NEAR key signs it (\(Presence.name)). Press Confirm.",
                             steps: [step("near", "OWNER · YOUR NEAR KEY", on ? "Freeze" : "Unfreeze", rules, .near)])
        }
    }

    /// `privateOn`: a private send through Confidential Intents, paid on that network.
    func acrossRoute(_ command: WalletCommand, _ r: (entry: SavedAddress, symbol: String, address: String), _ amount: Decimal?,
                             privateOn: String? = nil) -> MoveRoute {
        let ends = AddressCheck.ends(r.entry.address), title = privateOn.map(WalletCommand.placeName) ?? r.entry.network.title
        let quote = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        let what = "\(amount.map { Fmt.num($0, maxFraction: 9) } ?? "?") \(r.symbol)"
        let from = quote?.first?.way ?? "Solana"
        let steps = [
            step(from == "Solana" ? "sol" : ModuleNetwork(place: from.lowercased())?.logo ?? "usdc", "FROM · \(from.uppercased())", "USDC",
                 quote.map { $0.first.map(\.gets) ?? "no quote now · asked again every 30 s" } ?? "quoting…", RouteFill(rawValue: from.lowercased()) ?? .solana,
                 money: Self.quotedAmount(quote?.first?.gets).map { moneyMove("USDC", on: from.lowercased(), by: -$0, approx: true) } ?? []),
            privateOn == nil ? step("near", "SWAP · NEAR INTENTS", what, "exactly this much arrives", .check)
                : step("near", "PRIVATE · CONFIDENTIAL INTENTS", what, "exactly this much arrives · not linkable to your deposit", .check,
                       // What goes through the private hop: the payout itself, exactly (the rest of the USDC comes back).
                       money: amount.map { [MoneyMove(place: "Pays out", symbol: r.symbol, was: 0, after: $0)] } ?? []),
            step(privateOn.flatMap { ModuleNetwork(place: $0)?.logo } ?? r.entry.network.logo, "TO · \(r.entry.label?.uppercased() ?? "SAVED ADDRESS")", r.entry.name,
                 "\(ends.start) … \(ends.end) · \(title)", .check, address: r.entry.address),
        ]
        let warning = r.entry.network == .xrp && r.entry.memo.isEmpty
            ? "An exchange's XRP address needs its destination tag: without it the exchange can't credit you. Save the tag as this address's memo first."
            : firstSendWarning(r.entry)
        return MoveRoute(title: "Send \(what) \(privateOn == nil ? "" : "privately ")to \(r.entry.name)",
                         footer: (privateOn == nil
                            ? "NEAR Intents' 1Click turns USDC into \(r.symbol) on \(title) and pays this saved address exactly \(what). What's left of the USDC comes back. "
                            : "NEAR Intents' Confidential Intents pays this saved address exactly \(what) on \(title). On chain your deposit and that payout can't be matched to each other. What's left of the USDC comes back. ")
                            + "Its deposit address is fresh: it needs \(Presence.name) before anything is sent. Press Confirm.",
                         steps: steps, warning: warning)
    }

    /// Borrowing on Aave, paying it back, or ETH supplied as its collateral: the collateral, the move on Aave with the
    /// health factor before and after (quoted while the card waits) and where the money ends.
    func aaveDebtRoute(_ command: WalletCommand, _ amount: Decimal?, _ net: String) -> MoveRoute {
        let name = WalletCommand.placeName(net), logo = ModuleNetwork(place: net)?.logo ?? net
        let fill = RouteFill(rawValue: net) ?? .aave
        let q = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        func line(_ way: String) -> String? { q?.first(where: { $0.way == way }).map(\.gets) }
        let what = amount.map { Fmt.num($0, maxFraction: 6) } ?? "all"
        switch command {
        case .aaveRepay:
            // «All» is the debt as Aave counts it now, with its number; never the wallet's whole USDC.
            let owed = q?.first { $0.way == "debt" }?.worth
            let out = amount ?? owed.map { ($0 * Decimal(string: "1.001")!).rounded(6, .up) }
            let shown = out.map { "\(amount == nil ? "all ≈ " : "")\(Fmt.num($0, maxFraction: 6)) USDC" } ?? "all owed · reading…"
            return MoveRoute(title: "Repay \(amount == nil ? out.map { "all ≈ \(Fmt.num($0, maxFraction: 6))" } ?? "all" : what) USDC on Aave · \(name)",
                             footer: "An approve of what's owed (a tenth of a percent over, for the interest of the next blocks), then the repay — of this wallet's own debt only. Press Confirm.",
                             steps: [step(logo, "FROM · \(name.uppercased())", shown, "USDC on \(name)", fill,
                                          money: out.map { moneyMove("USDC", on: net, by: -$0) } ?? []),
                                     approve(shown, for: "Aave", logo: "aave", .aave),
                                     step("aave", "REPAY · AAVE", "\(what) USDC", "the debt goes down, the collateral stays", .aave)])
        case .aaveCollateral:
            return MoveRoute(title: "\(what) ETH as collateral on Aave · \(name)",
                             footer: "ETH wrapped into WETH, an exact approve, the supply to this wallet: it earns a little and can be borrowed against. Press Confirm.",
                             steps: [step(logo, "FROM · \(name.uppercased())", "\(what) ETH", "its fees stay", fill, money: moneyMove("ETH", on: net, by: amount.map { -$0 })),
                                     step("eth", "WRAP · WETH", "\(what) WETH", "the coin as a token, one to one", fill),
                                     step("aave", "COLLATERAL · AAVE", "\(what) ETH", "borrowable against, ≈ 80% of its value", .aave)])
        default:
            return MoveRoute(title: "Borrow \(what) USDC on Aave · \(name)",
                             footer: "One transaction: Aave lends \(what) USDC to this wallet against what it supplied there. If the health factor reaches 1, Aave sells "
                                + "the collateral at a penalty, and ihatecrypto won't borrow below 1.5. Pay it back with “repay all USDC on Aave”. Press Confirm.",
                             steps: [step("aave", "COLLATERAL · AAVE", line("collateral") ?? "reading…", "what you supplied on Aave on \(name)", .aave),
                                     step("aave", "BORROW · AAVE", "\(what) USDC", line("health").map { "health factor \($0)" } ?? "health factor: reading…", .aave),
                                     step(logo, "TO · \(name.uppercased())", "\(what) USDC", "your own address", fill, money: amount.map { moneyMove("USDC", on: net, by: $0) } ?? [])],
                             warning: line("liquidation").flatMap { $0.isEmpty ? nil : "Liquidation if \($0): Aave sells your collateral at a penalty. Keep an eye on it, or borrow less." })
        }
    }

    /// «Relay swap», or the bridge and the exchange it ends on («bridge:KyberSwap» → «Relay + KyberSwap»).
    static func wayName(_ way: String) -> String {
        way == "relay" ? "Relay swap" : way.hasPrefix("bridge:") ? "Relay + " + venueName(String(way.dropFirst(7))) : "Relay + an exchange"
    }
    /// An exchange as a card names it: «Uniswap v3» → «Uniswap», «Relay's swap» → «Relay».
    static func venueName(_ venue: String) -> String { venue.hasPrefix("Uniswap") ? "Uniswap" : venue == "Relay's swap" ? "Relay" : venue }
    static func venueLogo(_ venue: String) -> String { venue.hasPrefix("Uniswap") ? "uni" : venue == "KyberSwap" ? "kyber" : "relay" }
    static func stockWayName(_ way: String) -> String { way == "v4" ? "Uniswap v4" : way == "v3" ? "Uniswap v3" : "Relay swap" }

    /// The BUY step of a Robinhood Chain buy: the way that gives the most now, marked best, and what the others give.
    func stockBuyStep(_ symbol: String, _ ways: [(way: String, gets: String, worth: Decimal)]?, fallback: String) -> ActivityBubble {
        guard let ways else { return step("robinhood", "BUY · COMPARING", symbol, "Uniswap v4, v3 and Relay’s swap…", .robinhood) }
        guard let best = ways.first else { return step("robinhood", "BUY · UNISWAP", symbol, fallback, .robinhood) }
        let others = ways.dropFirst().map { "\(Self.stockWayName($0.way)) ≈ \($0.gets)" }
        return step(best.way == "relay" ? "relay" : "uni", "BUY · \(Self.stockWayName(best.way).uppercased()) · BEST", symbol,
                    "≈ \(best.gets)" + (others.isEmpty ? " · the only way that quotes it" : " · " + others.joined(separator: " · ")), .robinhood)
    }
}

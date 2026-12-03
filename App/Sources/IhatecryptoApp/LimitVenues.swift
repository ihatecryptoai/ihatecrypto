import Foundation
import IhatecryptoCore
import OneClickKit
import JupiterSwap

/// A limit order or a ladder of them on Solana can rest on Jupiter (on-chain, fills whole, 0.1%) or with NEAR Intents
/// (1Click: private, fills in parts, its partner key needed). With no venue named both are offered, their fees side by
/// side and the cheaper usable one marked (the owner, 2026-12-04: «чтобы оно сравнивалось где дешевле»).
extension Workspace {
    /// The orders a canonical command places on Solana with no venue named: one limit order, a ladder, or such orders
    /// joined by «then». nil for anything else, a venue named («Jupiter …», «… privately»), or the way just picked.
    func limitVenueOrders(_ canonical: String) -> [WalletCommand]? {
        // The latch lets the NEAR Intents card's own command through once; anything else that comes first ends it.
        let latch = limitChoice
        limitChoice = nil
        guard !canonical.contains(/(?i)\bprivately\b|1click|near\s+intents|jupiter/) else { return nil }
        let steps = (ChatRouter.steps(canonical) ?? [canonical]).flatMap { WalletCommand.ladder($0) ?? [$0] }
        let orders = steps.compactMap(WalletCommand.parse)
        // Under Jupiter's $5 an order only NEAR Intents can: nothing to compare.
        guard !orders.isEmpty, orders.count == steps.count, orders.allSatisfy({ $0.onJupiter != nil }),
              Self.limitSizes(orders).allSatisfy({ $0 >= JupiterTrigger.minimumUSD }) else { return nil }
        if latch == Self.joined(orders) { return nil }
        return orders
    }

    nonisolated static func joined(_ orders: [WalletCommand]) -> String { orders.map(\.summary).joined(separator: " then ") }

    /// What each venue charges for these orders, in dollars, at their limit prices: Jupiter keeps 0.1% of a fill (3 bps on
    /// a stablecoin pair); 1Click takes its partner fee (0.20%) and ihatecrypto's 0.05% from the deposit, and its payout
    /// costs a fixed network fee (≈ 0.00012 SOL on Solana, read from its orders 2026-11-12) an order.
    nonisolated static func limitFees(_ sizes: [Decimal], solPrice: Decimal) -> (jupiter: Decimal, oneClick: Decimal) {
        let total = sizes.reduce(0, +)
        let jupiter = total * Decimal(JupiterTrigger.feeBps(stablePair: false)) / 10_000
        let oneClick = total * Decimal(OneClick.orderFee.bps + 20) / 10_000 + Decimal(sizes.count) * Decimal(string: "0.00012")! * solPrice
        return (jupiter, oneClick)
    }

    /// Each order's worth in dollars at its limit: a buy's USDC, a sale's coins times its price.
    nonisolated static func limitSizes(_ orders: [WalletCommand]) -> [Decimal] {
        orders.map { c in
            guard case .limitOrder(let sell, _, _, let price, let x, _, _) = c else { return 0 }
            return sell ? x * price : x
        }
    }

    func offerLimitVenues(_ orders: [WalletCommand], note: String?) {
        let sizes = Self.limitSizes(orders), n = orders.count
        guard case .limitOrder(let sell, let coin, _, _, _, _, _)? = orders.first else { return }
        // A ladder's later orders are steps of a chain, whose balances aren't checked one by one: the whole is, here.
        let total = sizes.reduce(0, +)
        if !sell, let have = solana?.usdc, have < total {
            reply(say("These orders put in \(Fmt.usd(total)) of USDC on Solana, and there's \(Fmt.usd(have)). Nothing was prepared.",
                      "Эти ордера вносят \(Fmt.usd(total)) в USDC на Solana, а там \(Fmt.usd(have)). Ничего не подготовлено."), note: note)
            return
        }
        let fees = Self.limitFees(sizes, solPrice: markets["SOL"]?.markPx ?? 150)
        let m = Modules.current
        let jupiterOff = !m.allows(.jupiterLimit), jupiterNew = m.newIDs.contains("protocol.jupiterLimit") && m.isOn(.swaps) && m.isOn(.solana)
        let noKey = OneClick.key == nil
        let jupiterOK = !jupiterOff || jupiterNew, oneClickOK = !noKey
        let jupiterFirst = jupiterOK && (!oneClickOK || fees.jupiter <= fees.oneClick)
        let jupiterChain = Self.joined(orders.compactMap(\.onJupiter)), oneClickChain = Self.joined(orders)
        limitChoice = oneClickChain
        let many = n > 1
        func fee(_ x: Decimal) -> String { x < Decimal(string: "0.01")! ? say("under $0.01", "меньше $0.01") : "≈ " + Fmt.usd(x) }
        // 2 ордера, 5 ордеров, 21 ордер.
        let ordersRU = n % 10 == 1 && n % 100 != 11 ? "ордер" : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? "ордера" : "ордеров"
        var jupiterNote = say("\(fee(fees.jupiter)) in fees (0.1%) · fills whole at your price · seen on-chain",
                              "Комиссия \(fee(fees.jupiter)) (0,1%) · исполняется целиком по твоей цене · виден в блокчейне")
        if jupiterOff {
            jupiterNote += jupiterNew ? say(" · turns Jupiter limit orders on first", " · сначала включит лимитки Jupiter")
                : say(" · switched off: Settings › Modules › Swaps", " · выключено: Settings › Modules › Swaps")
        }
        var oneClickNote = say("\(fee(fees.oneClick)) in fees (0.25% and a payout) · hidden until it fills · fills in parts",
                               "Комиссия \(fee(fees.oneClick)) (0,25% и выплата) · скрыт до исполнения · исполняется частями")
        if noKey { oneClickNote += say(" · needs a NEAR Intents key: Settings › General", " · нужен ключ NEAR Intents: Settings › General") }
        let what = many ? say("\(n) orders on \(coin)", "\(n) \(ordersRU) на \(coin)") : say("The order on \(coin)", "Ордер на \(coin)")
        reply(say("\(what) can rest on Jupiter or with NEAR Intents, fees \(fee(fees.jupiter)) or \(fee(fees.oneClick)). Pick one below.",
                  "\(what) можно выставить на Jupiter или через NEAR Intents, комиссия \(fee(fees.jupiter)) или \(fee(fees.oneClick)). Выбери ниже."), note: note)
        offerCards([
            ChatRouter.Option(title: many ? say("Jupiter: \(n) orders on Solana", "Jupiter: \(n) \(ordersRU) на Solana") : say("Jupiter, on Solana", "Jupiter, на Solana"),
                              comment: jupiterNote,
                              command: jupiterOff && jupiterNew ? Self.moduleOn + "protocol.jupiterLimit" + Self.moduleThen + jupiterChain : jupiterChain,
                              recommended: jupiterFirst),
            ChatRouter.Option(title: say("NEAR Intents, private", "NEAR Intents, приватно"), comment: oneClickNote, command: oneClickChain,
                              recommended: !jupiterFirst && oneClickOK),
        ])
    }
}

import Foundation
import IhatecryptoCore

/// A basket in the chat: «buy BTC, ETH and SOL for 300 USDC evenly» as one chain of buys under one Confirm, and «rebalance
/// my basket» / «верни доли 40/30/30» as the sales and buys back to its shares (Basket).
extension Workspace {
    /// The wallet's last basket whose card was drawn: «rebalance my basket» and «верни доли 40/30/30» mean its coins.
    var lastBasket: Basket? {
        get { LocalStore.load(Self.scoped("basket") + ".json") }
        set { if let newValue { LocalStore.save(newValue, Self.scoped("basket") + ".json") } else { LocalStore.remove(Self.scoped("basket") + ".json") } }
    }

    /// `inChain`: a step of a chain, an alert or a schedule. A rebalance never runs as one (it works out its trades from
    /// the balances of its moment, and a second chain inside the first lost all but its first step): false = refused.
    @discardableResult
    func basket(_ reading: Basket.Reading, note: String?, inChain: Bool = false) async -> Bool {
        switch reading {
        case .problem(let why):
            reply(trouble(why), note: note)
            return true
        case .buy(let b, let usdc):
            let steps = b.steps(usdc)
            guard steps.allSatisfy(knows) else {
                reply(say("ihatecrypto can't buy every coin of that basket: \(steps.filter { !knows($0) }.joined(separator: ", ")). Nothing was prepared.",
                          "ihatecrypto не умеет купить каждую монету этой корзины: \(steps.filter { !knows($0) }.joined(separator: ", ")). Ничего не готовлю."), note: note)
                return true
            }
            // Real BTC pays 1Click a fixed ≈ 1,900 sat to land on the address: on a small share that's percents.
            let cb = b.coins.contains { $0.symbol == "BTC" && $0.network == nil }
            reply(say("Basket for \(Fmt.num(usdc)) USDC: \(b.split(usdc)).", "Корзина на \(Fmt.num(usdc)) USDC: \(b.split(usdc)).")
                  + (cb ? say(" BTC as cbBTC on Solana: real bitcoin pays ≈ $1 to arrive.", " BTC — это cbBTC на Solana: настоящий биткоин стоит ≈ $1 за доставку.") : ""),
                  note: note ?? "basket")
            await runSteps(steps)
            // Kept once its card waits: a basket refused before its card isn't «my basket».
            if pendingAction != nil || pendingAllocation != nil { lastBasket = b }
            return true
        case .rebalance(let named, let asked):
            if inChain {
                reply(trouble(.alone), note: note)
                return false
            }
            guard let coins = named ?? lastBasket?.coins else {
                reply(say("Which coins? For example “rebalance BTC, ETH and SOL 40/30/30”.", "Какие монеты? Например «верни доли BTC, ETH и SOL 40/30/30»."), note: note)
                return true
            }
            if let asked, asked.count != coins.count {
                reply(trouble(.counts(coins: coins.count, shares: asked.count)), note: note)
                return true
            }
            // Read once at least: before, every coin would read 0 and the shares be worked out of nothing.
            guard balancesLoaded, solana != nil else {
                reply(say("The balances are still being read: ask again in a moment.", "Балансы ещё загружаются: попроси ещё раз через минуту."), note: note)
                return true
            }
            let shares = asked ?? (named == nil ? lastBasket?.shares : nil) ?? Array(repeating: 100 / Decimal(coins.count), count: coins.count)
            let b = Basket(coins: coins, shares: shares)
            var held: [(amount: Decimal, price: Decimal)] = []
            for c in coins {
                guard let h = basketHeld(c) else {
                    reply(say("No price for \(c.label) right now, so the shares can't be worked out. Nothing was prepared.",
                              "Сейчас нет цены \(c.label), долю не посчитать. Ничего не готовлю."), note: note)
                    return true
                }
                held.append(h)
            }
            let steps = b.rebalance(held: held)
            guard !steps.isEmpty else {
                reply(say("Already at \(b.sharesText) within a dollar: \(b.now(held)). Nothing to move.",
                          "Доли уже \(b.sharesText) с точностью до доллара: \(b.now(held)). Двигать нечего."), note: note)
                return true
            }
            reply(say("Now \(b.now(held)). Back to \(b.sharesText): sales first, their USDC pays the buys, 1% less for the swaps' costs.",
                      "Сейчас \(b.now(held)). Возвращаю к \(b.sharesText): сначала продажи, их USDC оплачивает покупки, на 1% меньше — запас на комиссии."), note: note ?? "basket")
            await runSteps(steps)
            if pendingAction != nil || pendingAllocation != nil { lastBasket = b }
            return true
        }
    }

    /// Why a basket can't be done as written, in the person's language.
    func trouble(_ t: Basket.Trouble) -> String {
        switch t {
        case .counts(let c, let n):
            return say("That's \(c) coins and \(n) shares: give one share per coin, for example “\(Self.evenShares(c))”.",
                       "Монет \(c), а долей \(n): дай по доле на монету, например «\(Self.evenShares(c))».")
        case .over(let p):
            return say("The shares add up to \(Fmt.num(p))%, more than 100%.", "Доли в сумме \(Fmt.num(p))%, больше 100%.")
        case .notHundred(let p):
            return say("The shares add up to \(Fmt.num(p))%, not 100%.", "Доли в сумме \(Fmt.num(p))%, а не 100%.")
        case .howMuch(let coins):
            let list = coins.joined(separator: ", ")
            return say("How much for all of them together? For example “buy \(list) for 300 USDC evenly”.",
                       "На какую сумму всё вместе? Например «купи \(list) на 300$ поровну».")
        case .realBitcoin:
            return say("A rebalance trades on Solana and the networks with a wallet here: real bitcoin on its own address isn't in it. Name BTC alone for cbBTC.",
                       "Доли выравниваются на Solana и в сетях с кошельком здесь: настоящего биткоина на своём адресе в них нет. Назови просто BTC — это cbBTC.")
        case .howOften:
            return say("How often? For example “every monday: buy BTC, ETH and SOL for 50 USDC evenly”.",
                       "Как часто? Например «каждый понедельник покупай BTC, ETH и SOL на 50$ поровну».")
        case .zero(let coin):
            return say("\(coin) gets no share: give each coin more than 0%, or leave it out.", "\(coin) не досталось доли: дай каждой монете больше 0% или убери её.")
        case .alone:
            return say("A rebalance runs on its own, not as a step of a chain, an alert or a schedule: it works out what to sell and buy from the balances of that moment.",
                       "Выравнивание долей идёт отдельной командой, не шагом цепочки, алерта или расписания: что продать и купить, оно считает по балансам в ту минуту.")
        }
    }

    static func evenShares(_ n: Int) -> String {
        guard n > 0 else { return "" }
        let base = 100 / n
        return ([String(100 - base * (n - 1))] + Array(repeating: String(base), count: n - 1)).joined(separator: "/")
    }

    /// How much of a basket's coin the wallet holds where the basket buys it, and its price now. nil without a price.
    func basketHeld(_ c: Basket.Coin) -> (amount: Decimal, price: Decimal)? {
        switch c.network {
        case nil, "solana"?:
            // 0.01 SOL stays for fees (the executor keeps it on any SOL sale): never part of the share.
            if c.symbol == "SOL" { return coinPrice("SOL").map { (max(0, (solana?.sol ?? 0) - Decimal(string: "0.01")!), $0) } }
            let mint = SpotAsset.all.first { $0.symbol == c.symbol }?.mint
            let token = solana?.tokens.first { t in mint.map { t.contract == $0 } ?? (t.symbol.uppercased() == c.symbol.uppercased()) }
            return (token?.price ?? coinPrice(c.symbol)).map { (token?.amount ?? 0, $0) }
        case "near"?:
            // Native NEAR only: what a sale of it sells (wNEAR on the account isn't in it).
            return coinPrice("NEAR").map { (nearNative, $0) }
        case let net?:
            // A network's own coin is gas, kept apart from its tokens: Base's and Robinhood's ETH in their own reads.
            let own = ["base": "ETH", "arbitrum": "ETH", "ethereum": "ETH", "optimism": "ETH", "robinhood": "ETH", "polygon": "POL", "bnb": "BNB",
                       "hyperevm": "HYPE"][net] == c.symbol
            if own, net == "base" { return coinPrice(c.symbol).map { (base?.eth ?? 0, $0) } }
            if own, net == "robinhood" { return coinPrice(c.symbol).map { (robinhood?.eth ?? 0, $0) } }
            let h = holdings.first { $0.chain == net && (own ? $0.native : $0.symbol.uppercased() == c.symbol.uppercased()) }
            return (h?.price ?? coinPrice(c.symbol)).map { (h?.amount ?? 0, $0) }
        }
    }
}

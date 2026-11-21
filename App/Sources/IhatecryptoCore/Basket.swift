import Foundation

/// Several coins for one sum: «buy BTC, ETH and SOL for 300 USDC evenly», «купи биткоин, эфир и солану на 300$ 40/30/30».
/// It becomes one chain of buys, one per coin, under one Confirm (the owner, 2026-11-21: «купи BTC, ETH и SOL на 300$
/// поровну» should draw one card). «rebalance BTC, ETH and SOL 40/30/30» / «верни доли 40/30/30» sells what is over its
/// share and buys what is under.
public struct Basket: Equatable, Sendable, Codable {
    public struct Coin: Equatable, Hashable, Sendable, Codable {
        /// «BTC», «ETH», «SOL», «BONK».
        public let symbol: String
        /// Where it's bought: nil = the plain buy's place (Solana for SOL, BTC as cbBTC, ETH as Portal's); «base», «bitcoin»…
        public let network: String?

        public init(_ symbol: String, on network: String? = nil) { self.symbol = symbol; self.network = network }

        /// Its own coin on that network (ETH on Base): bought with the swap form, never as WETH.
        var networkCoin: Bool {
            switch network {
            case "base", "arbitrum", "ethereum", "optimism": symbol == "ETH"
            case "polygon": symbol == "POL"
            case "bnb": symbol == "BNB"
            default: false
            }
        }

        /// The buy form ChatRouter.forms gives for this coin.
        public func buy(_ usdc: Decimal) -> String {
            let n = Basket.text(usdc)
            switch network {
            case "bitcoin": return "buy BTC on bitcoin for \(n) USDC"
            case "hyperliquid": return "buy \(symbol) on hyperliquid spot for \(n) USDC"
            case nil, "solana", "near":
                if symbol == "NEAR" { return "buy NEAR for \(n) USDC" }
                return Basket.plain.contains(symbol) ? "buy \(symbol) for \(n) USDC" : "buy \(symbol) on solana for \(n) USDC"
            case let net?: return networkCoin ? "swap \(n) USDC for \(symbol) on \(net)" : "buy \(symbol) on \(net) for \(n) USDC"
            }
        }

        /// The sale form for `amount` of the coin; its USDC comes back to Solana, where the buys after it are paid from.
        public func sell(_ amount: Decimal) -> String {
            let n = Basket.text(amount)
            switch network {
            case "hyperliquid": return "sell \(n) \(symbol) on hyperliquid spot"
            case nil, "solana": return Basket.plain.contains(symbol) ? "sell \(n) \(symbol)" : "sell \(n) \(symbol) on solana"
            case "near": return "sell \(n) NEAR"
            case let net?: return networkCoin ? "swap \(n) \(symbol) for USDC on \(net)" : "sell \(n) \(symbol) on \(net)"
            }
        }

        /// The sale of all of it, in the form that spends what's there when it runs (SOL keeps its fee reserve).
        public var sellAll: String {
            switch network {
            case "hyperliquid": "sell all \(symbol) on hyperliquid spot"
            case nil, "solana": Basket.plain.contains(symbol) ? "sell all \(symbol)" : "sell all \(symbol) on solana"
            case "near": "sell NEAR"
            case let net?: networkCoin ? "swap all \(symbol) for USDC on \(net)" : "sell all \(symbol) on \(net)"
            }
        }

        public var label: String {
            switch network {
            case nil, "near"?: symbol
            case "bitcoin"?: "\(symbol) on Bitcoin"
            case let net?: "\(symbol) on \(net.capitalized)"
            }
        }
    }

    public let coins: [Coin]
    /// Each coin's share in percent, in the coins' order; they add up to 100.
    public let shares: [Decimal]

    public init(coins: [Coin], shares: [Decimal]) { self.coins = coins; self.shares = shares }

    public enum Reading: Equatable, Sendable {
        /// Buy the basket for `usdc` in all.
        case buy(Basket, usdc: Decimal)
        /// Back to these shares: nil coins = the last basket's, nil shares = its shares (or even).
        case rebalance(coins: [Coin]?, shares: [Decimal]?)
        /// It reads as a basket but can't be done as written: why, said instead of guessing.
        case problem(Trouble)
    }

    /// Why a basket can't be done as written; the chat says it in the person's language (Workspace.basket).
    public enum Trouble: Equatable, Sendable {
        /// So many coins, so many shares.
        case counts(coins: Int, shares: Int)
        /// The percents add up to more than 100.
        case over(Decimal)
        /// Every coin has a percent and they don't add up to 100.
        case notHundred(Decimal)
        /// No sum for the coins named.
        case howMuch([String])
        /// A rebalance names real bitcoin on its own address.
        case realBitcoin
        /// A repeat the schedule form can't take.
        case howOften
        /// A rebalance as a step of a chain, an alert or a schedule: it works out its trades from the balances of the moment.
        case alone
        /// A coin whose share comes to nothing (the others' already add up to 100, or a 0 in «100/0/0»).
        case zero(String)

        /// In English, for logs and tests.
        public var english: String {
            switch self {
            case .counts(let c, let n): "That's \(c) coins and \(n) shares: give one share per coin, for example “\(Basket.even(c))”."
            case .over(let p): "The shares add up to \(Basket.text(p))%, more than 100%."
            case .notHundred(let p): "The shares add up to \(Basket.text(p))%, not 100%."
            case .howMuch(let coins): "How much for all of them together? For example “buy \(coins.joined(separator: ", ")) for 300 USDC evenly”."
            case .realBitcoin: "A rebalance trades on Solana and the networks with a wallet here: real bitcoin on its own address isn't in it. Name BTC alone for cbBTC."
            case .howOften: "How often? For example “every monday: buy BTC, ETH and SOL for 50 USDC evenly”."
            case .alone: "A rebalance runs on its own, not as a step: it works out what to sell and buy from the balances of that moment."
            case .zero(let coin): "\(coin) gets no share: give each coin more than 0%, or leave it out."
            }
        }
    }

    /// «34/33/33» for three coins: shares that add up to 100.
    static func even(_ n: Int) -> String {
        guard n > 0 else { return "" }
        let base = 100 / n
        return ([String(100 - base * (n - 1))] + Array(repeating: String(base), count: n - 1)).joined(separator: "/")
    }

    /// A rebalance named in `step` (a chain's, an alert's or a schedule's): those don't run as steps.
    public static func isRebalance(_ step: String) -> Bool {
        if case .rebalance? = read(step) { return true }
        return false
    }

    /// The coins the plain buy form takes without a network (ChatRouter.forms, SPOT ON SOLANA).
    static let plain: Set<String> = ["SOL", "BTC", "ETH", "JUP", "JitoSOL"]

    /// A basket read from a command or a message; nil when it isn't one (one coin, a chain, a schedule, a sale).
    public static func read(_ text: String) -> Reading? {
        // Case is kept: a ticker is a known name, a word in capitals («BONK») or one with «$»; «every», «week» and «from»
        // in lower case are words, never coins.
        var rest = IntentParser.plainNumbers(text).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!")))
        let q = rest.lowercased()
        // A chain, a schedule or an alert carries its own steps: a basket is one of them, read there. Stocks keep their form.
        guard !q.contains(":"), q.firstMatch(of: /\bthen\b|\bпотом\b|\bзатем\b/) == nil,
              q.firstMatch(of: /\b(?:sell|swap|продай\w*|поменяй|обменяй|stocks?|акци\w*|tokens?|токен\w*)\b/) == nil else { return nil }
        // On repeat: the schedule form takes it (asSchedule); a repeat it can't read is asked about, never bought now.
        let repeating = q.firstMatch(of: Self.repeatWords) != nil
        let rebalancing = q.firstMatch(of: /^(?:please\s+)?(?:rebalance|ребаланс\w*|(?:верни|выровняй|восстанови)\s+(?:доли|пропорци\w*|корзин\w*))/) != nil
        guard rebalancing || q.firstMatch(of: /^(?:please\s+)?(?:buy|купи\w*|закупи\w*|прикупи\w*|набери|приобрет\w*|возьми)\b/) != nil else { return nil }

        // «BTC на 100$ и ETH на 50$»: a sum per coin is a chain of buys, not a basket.
        guard rest.matches(of: /(?i)(?:\bfor\b|\bна\b|\bза\b)\s+\$?\s*\d/).count <= 1 || rebalancing else { return nil }
        // «по 100$», «100 USDC each»: so much per coin.
        var each: Decimal?
        if let m = rest.firstMatch(of: /(?i)\bпо\s+\$?\s*(\d+(?:[.,]\d+)?)\s*(?:usdc|usd|\$|долл\w*|бакс\w*)?/)
            ?? rest.firstMatch(of: /(?i)\$?\s*(\d+(?:[.,]\d+)?)\s*(?:usdc|usd|\$|dollars?)?\s+(?:each|apiece)\b(?!\s+(?:day|week|month|hour|monday|tuesday|wednesday|thursday|friday|saturday|sunday))/) {
            each = number(m.1)
            rest.removeSubrange(m.range)
        }
        // «for 300 USDC», «на 300$», «за 300 долларов», «$300»: the sum for all of them.
        var total: Decimal?
        if each == nil, let m = rest.firstMatch(of: /(?i)(?:\bfor\b|\bна\b|\bза\b|\bworth\b)\s+\$?\s*(\d+(?:[.,]\d+)?)\s*(?:usdc|usd|\$|dollars?|долл\w*|бакс\w*)?/)
            ?? rest.firstMatch(of: /\$\s*(\d+(?:[.,]\d+)?)/) ?? rest.firstMatch(of: /(?i)(\d+(?:[.,]\d+)?)\s*(?:usdc|usd|\$|dollars?|долл\w*|бакс\w*)/) {
            total = number(m.1)
            rest.removeSubrange(m.range)
        }
        // «40/30/30»: the shares in the coins' order (proportions when they don't add up to 100: «2/1/1»).
        var slashed: [Decimal]?
        if let m = rest.firstMatch(of: /\d+(?:[.,]\d+)?(?:\s*\/\s*\d+(?:[.,]\d+)?)+/) {
            slashed = m.0.split(separator: "/").compactMap { number($0.trimmingCharacters(in: .whitespaces)) }
            rest.removeSubrange(m.range)
        }
        let evenly = q.firstMatch(of: /поровну|в\s+равных\s+дол\w*|равными\s+дол\w*|\bevenly\b|\bequally\b|equal\s+(?:parts|shares)|пополам/) != nil

        // The coins in order, up to «from …» (where the money comes from), with a share written after one («BTC 40%») and a
        // network after one («ETH on base»).
        let words = rest.replacing(/[,;&+()«»"]/, with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
        var coins: [Coin] = [], percent: [Coin: Decimal] = [:], real = false, i = 0
        while i < words.count {
            let w = words[i], l = w.lowercased()
            if ["from", "из", "со", "с"].contains(l) { break }
            if l.wholeMatch(of: /real|native|настоящ\w*|нативн\w*|реальн\w*/) != nil { real = true; i += 1; continue }
            if let m = l.wholeMatch(of: /(\d+(?:[.,]\d+)?)%?/), let last = coins.last, percent[last] == nil,
               l.hasSuffix("%") || words.indices.contains(i + 1) && (words[i + 1].hasPrefix("%") || words[i + 1].lowercased().wholeMatch(of: /процент\w*|percent/) != nil) {
                percent[last] = number(m.1)
                i += 1
                continue
            }
            if ["on", "на", "в", "во"].contains(l), words.indices.contains(i + 1), let net = network(words[i + 1].lowercased()), let last = coins.popLast() {
                let placed = Coin(last.symbol, on: last.symbol == "BTC" && net == "bitcoin" ? "bitcoin" : net == "solana" || net == "bitcoin" ? last.network : net)
                coins.append(placed)
                if let p = percent.removeValue(forKey: last) { percent[placed] = p }
                i += 2
                continue
            }
            if let symbol = coin(w) {
                // NEAR is the NEAR account's own coin: bought there, sold and counted there.
                let c = Coin(symbol, on: symbol == "BTC" && real ? "bitcoin" : symbol == "NEAR" ? "near" : nil)
                if !coins.contains(c) { coins.append(c) }
                real = false
            }
            i += 1
        }
        if rebalancing {
            // «rebalance USDC» is the yields form: a basket's rebalance names two coins, its shares or the basket.
            guard coins.count >= 2 || slashed != nil || q.firstMatch(of: /basket|корзин|доли|пропорци|weights|shares/) != nil else { return nil }
            if repeating { return .problem(.alone) }
            if !coins.isEmpty, let slashed, slashed.count != coins.count { return .problem(.counts(coins: coins.count, shares: slashed.count)) }
            if coins.contains(where: { $0.network == "bitcoin" }) { return .problem(.realBitcoin) }
            if let slashed, nothing(slashed) { return .problem(.notHundred(0)) }
            if coins.isEmpty { return .rebalance(coins: nil, shares: slashed.map(normalized)) }
            // Shares that don't add up are said, never turned into even ones.
            // A 0 here is a coin sold whole: «rebalance BTC and SOL 0/100».
            do { return .rebalance(coins: coins, shares: try split(coins, slashed: slashed, percent: percent)) } catch { return .problem((error as? Problem)?.trouble ?? .howOften) }
        }
        guard coins.count >= 2 else { return nil }
        if repeating { return .problem(.howOften) }
        if let slashed, slashed.count != coins.count { return .problem(.counts(coins: coins.count, shares: slashed.count)) }
        let split: [Decimal]
        do { split = try shares(coins, slashed: evenly ? nil : slashed, percent: evenly ? [:] : percent) } catch { return .problem((error as? Problem)?.trouble ?? .howOften) }
        guard let usdc = each.map({ $0 * Decimal(coins.count) }) ?? total, usdc > 0 else { return .problem(.howMuch(coins.map(\.symbol))) }
        return .buy(Basket(coins: coins, shares: each != nil ? Array(repeating: 100 / Decimal(coins.count), count: coins.count) : split), usdc: usdc)
    }

    /// A step of a chain or a schedule that is a basket buy: its buys, one per coin. nil for any other step.
    public static func expand(_ step: String) -> [String]? {
        guard case .buy(let b, let usdc)? = read(step) else { return nil }
        return b.steps(usdc)
    }

    /// A repeat in a request: «every week», «each monday», «every month on the 1st at 9:00», «каждую неделю».
    nonisolated(unsafe) static let repeatWords = /(?i)\b(?:every|each)\s+(?:day|week|month|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d+\s+(?:hours|days|weeks|months))\b|\bкажд\w*\s+(?:день|недел\w*|месяц\w*|понедельник|вторник|сред\w*|четверг|пятниц\w*|суббот\w*|воскресень\w*|\d+)|ежедневн\w*|еженедельн\w*|ежемесячн\w*/

    /// «buy BTC, ETH and SOL for 50 USDC every week» (the repeat anywhere, «each week», «every month on the 1st», «каждую
    /// неделю»): a basket bought on repeat, as the schedule form («every week: buy …»). nil for anything else (a single
    /// coin's recurring buy keeps its own form).
    public static func asSchedule(_ text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let english = /(?i)\s*\b(?:every|each)\s+(day|week|month|monday|tuesday|wednesday|thursday|friday|saturday|sunday|\d+\s+(?:hours|days|weeks|months))\b(?:\s+on\s+the\s+(\d{1,2})(?:st|nd|rd|th))?(?:\s+at\s+(\d{1,2}:\d\d))?/
        let russian = /(?i)\s*\bкажд\w*\s+(день|недел\w*|месяц\w*|понедельник|вторник|сред\w*|четверг|пятниц\w*|суббот\w*|воскресень\w*)(?:\s+в\s+(\d{1,2}:\d\d))?/
        var head: String, range: Range<String.Index>
        if let m = t.firstMatch(of: english) {
            head = "every \(m.1.lowercased())" + (m.2.map { " on the \(ordinal(Int($0) ?? 1))" } ?? "") + (m.3.map { " at \($0)" } ?? "")
            range = m.range
        } else if let m = t.firstMatch(of: russian) {
            let w = m.1.lowercased()
            let day = ["пон": "monday", "вто": "tuesday", "сре": "wednesday", "чет": "thursday", "пят": "friday", "суб": "saturday", "вос": "sunday"]
                .first { w.hasPrefix($0.key) }?.value
            head = "every " + (day ?? (w.hasPrefix("день") ? "day" : w.hasPrefix("недел") ? "week" : "month")) + (m.2.map { " at \($0)" } ?? "")
            range = m.range
        } else { return nil }
        var rest = t
        rest.removeSubrange(range)
        rest = rest.replacing(/\s{2,}/, with: " ").trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.")))
        guard case .buy? = read(rest) else { return nil }
        return "\(head): \(rest)"
    }

    static func ordinal(_ n: Int) -> String {
        let suffix = (11...13).contains(n % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][n % 10] ?? "th"
        return "\(n)\(suffix)"
    }

    /// The buys, one per coin, each its share of `usdc` in cents: the last takes what rounding left, so they add up.
    public func steps(_ usdc: Decimal) -> [String] { zip(coins, amounts(usdc)).map { $0.buy($1) } }

    public func amounts(_ usdc: Decimal) -> [Decimal] {
        var out = shares.dropLast().map { Self.round(usdc * $0 / 100, places: 2) }
        out.append(usdc - out.reduce(0, +))
        return out
    }

    /// «BTC 100 · ETH 100 · SOL 100»: each coin's part of `usdc`.
    public func split(_ usdc: Decimal) -> String {
        zip(coins, amounts(usdc)).map { "\($0.label) \(Self.text($1))" }.joined(separator: " · ")
    }

    /// The sales and buys that bring `held` (each coin's amount and price, in the coins' order) to the shares. Moves
    /// under `least` dollars are skipped; sales come first, their USDC pays the buys, which take 1 % less for the swaps'
    /// costs. Empty when every coin is within `least` of its share.
    public func rebalance(held: [(amount: Decimal, price: Decimal)], least: Decimal = 1) -> [String] {
        guard held.count == coins.count, shares.count == coins.count else { return [] }
        let values = held.map { $0.amount * $0.price }, total = values.reduce(0, +)
        guard total > 0 else { return [] }
        var sells: [String] = [], buys: [String] = []
        for (k, coin) in coins.enumerated() {
            let gap = values[k] - total * shares[k] / 100
            if shares[k] <= 0, values[k] > least {
                // Out of the basket: all of it, as spendable when it runs (an earlier sale's fee may have taken some SOL).
                sells.append(coin.sellAll)
            } else if gap > least, held[k].price > 0 {
                sells.append(coin.sell(min(held[k].amount, Self.down(gap / held[k].price, places: 8))))
            } else if -gap > least {
                buys.append(coin.buy(Self.cents(-gap * Decimal(string: "0.99")!)))   // down: never more than the sales bring
            }
        }
        return sells + buys
    }

    /// What each coin's share is now, in percent, for the reply: «BTC 46% · ETH 24% · SOL 30%».
    public func now(_ held: [(amount: Decimal, price: Decimal)]) -> String {
        let values = held.map { $0.amount * $0.price }, total = values.reduce(0, +)
        guard total > 0 else { return "" }
        return zip(coins, values).map { "\($0.label) \(Self.text(Self.down($1 / total * 100, places: 0)))%" }.joined(separator: " · ")
    }

    public var sharesText: String { shares.map { Self.text(Self.down($0, places: 1)) }.joined(separator: "/") }

    // MARK: Reading

    struct Problem: Error { let trouble: Trouble }

    static func shares(_ coins: [Coin], slashed: [Decimal]?, percent: [Coin: Decimal]) throws -> [Decimal] {
        let out = try split(coins, slashed: slashed, percent: percent)
        if let i = out.firstIndex(where: { $0 <= 0 }) { throw Problem(trouble: .zero(coins[i].symbol)) }
        return out
    }

    static func split(_ coins: [Coin], slashed: [Decimal]?, percent: [Coin: Decimal]) throws -> [Decimal] {
        if let slashed {
            guard !nothing(slashed) else { throw Problem(trouble: .notHundred(0)) }
            return normalized(slashed)
        }
        let given = percent.values.reduce(0, +)
        guard given <= 100 else { throw Problem(trouble: .over(given)) }
        let without = coins.filter { percent[$0] == nil }
        if without.isEmpty, given != 100 { throw Problem(trouble: .notHundred(given)) }
        let each = without.isEmpty ? 0 : (100 - given) / Decimal(without.count)
        return coins.map { percent[$0] ?? each }
    }

    static func normalized(_ parts: [Decimal]) -> [Decimal] {
        let sum = parts.reduce(0, +)
        return sum > 0 ? parts.map { $0 / sum * 100 } : parts
    }

    /// Shares said as «0/0»: nothing to aim at (it would sell every coin and buy none).
    static func nothing(_ parts: [Decimal]) -> Bool { parts.reduce(0, +) <= 0 }


    /// A coin by its name: the usual ones in either language and case, any other as a ticker in capitals or with «$».
    static func coin(_ word: String) -> String? {
        let w = word.lowercased()
        if w.hasPrefix("биткоин") || w.hasPrefix("битк") || w == "bitcoin" || w == "btc" || w == "cbbtc" { return "BTC" }
        if w.hasPrefix("эфир") && !w.hasPrefix("эфириум") || ["eth", "ether"].contains(w) { return "ETH" }
        if w.hasPrefix("солан") || ["sol", "solana", "сол", "солу", "сола"].contains(w) { return "SOL" }
        if w.hasPrefix("джито") || w == "jitosol" { return "JitoSOL" }
        if w.hasPrefix("юпитер") || w.hasPrefix("джуп") || w == "jup" { return "JUP" }
        if w.hasPrefix("неар") || w == "near" { return "NEAR" }
        if w.hasPrefix("хайп") || w == "hype" { return "HYPE" }
        if let m = word.wholeMatch(of: /\$([A-Za-z][A-Za-z0-9]{1,9})/) { return String(m.1).uppercased() }
        guard word.wholeMatch(of: /[A-Z][A-Z0-9]{1,9}/) != nil, !["USDC", "USD", "USDT", "AND", "FOR", "ON"].contains(word) else { return nil }
        return word
    }

    static func network(_ w: String) -> String? {
        switch w {
        case "solana", "солане", "солана", "solanа": "solana"
        case let n where n.hasPrefix("бейс") || n.hasPrefix("бейз") || n == "base": "base"
        case let n where n.hasPrefix("арбитрум") || n == "arbitrum": "arbitrum"
        case let n where n.hasPrefix("эфириум") || n == "ethereum" || n == "mainnet": "ethereum"
        case let n where n.hasPrefix("оптимизм") || n == "optimism": "optimism"
        case let n where n.hasPrefix("полигон") || n == "polygon": "polygon"
        case let n where n.hasPrefix("бнб") || n == "bnb" || n == "bsc": "bnb"
        case let n where n.hasPrefix("хайперликвид") || n == "hyperliquid": "hyperliquid"
        case "bitcoin", "биткоине", "биткоин": "bitcoin"
        default: nil
        }
    }

    static func number<S: StringProtocol>(_ s: S) -> Decimal? { Decimal(string: s.replacingOccurrences(of: ",", with: ".")) }

    // MARK: Numbers

    static func cents(_ d: Decimal) -> Decimal { down(d, places: 2) }

    static func down(_ d: Decimal, places: Int) -> Decimal { round(d, places: places, .down) }

    static func round(_ d: Decimal, places: Int, _ mode: NSDecimalNumber.RoundingMode = .plain) -> Decimal {
        var x = d, out = Decimal()
        NSDecimalRound(&out, &x, places, mode)
        return out
    }

    /// Plain digits, no grouping, as the forms write numbers: «33.33», «0.00012».
    static func text(_ d: Decimal) -> String { NSDecimalNumber(decimal: d).stringValue }
}

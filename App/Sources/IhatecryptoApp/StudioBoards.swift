import AppKit
import DeFiYields
import HyperliquidSigning
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import LLMCore
import SwiftUI
import TradeExecution
import WalletCore

// Boards drawn on the canvas next to a plan: templates, take-profit choices, a position, the price ruler, yields.

/// Ready phrases for the schemes ihatecrypto builds; a tap puts the phrase into the field.
struct TemplatesPanel: View {
    let pick: (String) -> Void

    static let templates: [(title: String, phrase: String, colors: [UInt32])] = [
        ("Trade by the book", "long ETH by the book", [0x9945FF, 0x4615C8, 0x072723]),
        ("Short on a pullback", "short oil on a 2% pullback by the book", [0x072723, 0x97FCE4]),
        ("Best rates", "spread USDC across the best rates", [0x2775CA, 0x131D27, 0x082A56]),
        ("Where to keep it", "where to keep USDC", [0x2775CA, 0xC7F284]),
        ("Every week", "buy SOL for 2 USDC every week", [0x2775CA, 0x9945FF]),
        ("Back to Solana", "withdraw 1 USDC to Solana", [0x072723, 0x4615C8, 0x9945FF]),
        ("Protect a position", "move stop to breakeven", [0x072723, 0xF59E0B]),
        ("Stake SOL", "stake 0.01 SOL", [0x9945FF, 0x1F9D6A]),
        ("Aave on Base", "lend 2 USDC on Aave", [0x2775CA, 0x0052FF, 0xB6509E]),
        ("Price alert", "alert me when ETH is below 2,500", [0x627EEA, 0xF59E0B]),
        ("Buy a stock token", "buy SpaceX stock for 2 USDC", [0x2775CA, 0x4615C8, 0xCCFF00]),
        ("Profit and loss", "profit and loss week", [0x0B7A55, 0xB42318]),
        ("What's moving", "what's moving", [0xF59E0B, 0x072723]),
        ("Chart a coin", "chart SOL week", [0x9945FF, 0x072723]),
        ("Buy a memecoin", "buy BONK on solana for 1 USDC", [0x2775CA, 0xF7931A]),
        ("Swap on Base", "swap 2 USDC for ETH on base", [0x2775CA, 0x0052FF, 0x627EEA]),
        ("Move to Base", "move 2 USDC from Solana to Base", [0x9945FF, 0x2775CA, 0x0052FF]),
        ("Sweep dust", "sweep dust", [0xF59E0B, 0x2775CA]),
        ("Claim rewards", "claim rewards", [0x1F9D6A, 0x0052FF]),
        ("Hyperliquid spot", "buy HYPE on hyperliquid spot for 10 USDC", [0x072723, 0x97FCE4]),
        ("Trade gold", "long gold by the book", [0xD4AF37, 0x072723]),
        ("Make a multisig", "make a multisig", [0x0052FF, 0x072723])
    ]

    /// The start screen's block cards: a picture, its colour and one line on what the block does.
    static let looks: [String: (icon: String, light: UInt32, dark: UInt32, line: String)] = [
        "Trade by the book": ("chart.line.uptrend.xyaxis", 0x0B7A55, 0x6FF0B4, "long ETH with a stop"),
        "Short on a pullback": ("arrow.down.right", 0xB42318, 0xFF9C8F, "short oil on a bounce"),
        "Best rates": ("percent", 0x1D4ED8, 0x7FB2FF, "free USDC where it earns most"),
        "Where to keep it": ("building.columns", 0x4D7C0F, 0xC7F284, "compare where USDC earns"),
        "Every week": ("calendar", 0x6D28D9, 0xC9A4FF, "a small SOL buy every week"),
        "Back to Solana": ("arrow.uturn.left", 0xB45309, 0xF2C14E, "1 USDC home from Hyperliquid"),
        "Protect a position": ("shield.lefthalf.filled", 0xB45309, 0xF2C14E, "move your stop to the entry"),
        "Stake SOL": ("leaf", 0x0B7A55, 0x6FF0B4, "earn the staking yield on SOL"),
        "Aave on Base": ("banknote", 0x1D4ED8, 0x7FB2FF, "lend 2 USDC on Aave"),
        "Price alert": ("bell", 0xB45309, 0xF2C14E, "a ping when ETH drops below 2,500"),
        "Buy a stock token": ("building.2", 0x6D28D9, 0xC9A4FF, "SpaceX stock for 2 USDC"),
        "Profit and loss": ("chart.bar.xaxis", 0x0B7A55, 0x6FF0B4, "what you made or lost this week"),
        "What's moving": ("flame", 0xB45309, 0xF2C14E, "the biggest movers right now"),
        "Chart a coin": ("chart.xyaxis.line", 0x6D28D9, 0xC9A4FF, "SOL's last week on a chart"),
        "Buy a memecoin": ("pawprint", 0xB45309, 0xF2C14E, "BONK for 1 USDC on Solana"),
        "Swap on Base": ("arrow.left.arrow.right", 0x1D4ED8, 0x7FB2FF, "USDC for ETH on Uniswap"),
        "Move to Base": ("arrow.right.circle", 0x1D4ED8, 0x7FB2FF, "2 USDC over Relay in seconds"),
        "Sweep dust": ("sparkles", 0xB45309, 0xF2C14E, "small leftovers back to USDC"),
        "Claim rewards": ("gift", 0x0B7A55, 0x6FF0B4, "what Merkl owes your wallet"),
        "Hyperliquid spot": ("drop", 0x0B7A55, 0x6FF0B4, "HYPE itself, no leverage"),
        "Trade gold": ("medal", 0xB45309, 0xF2C14E, "gold with stop and take set"),
        "Make a multisig": ("key", 0x1D4ED8, 0x7FB2FF, "a vault that needs several keys"),
    ]

    /// What each template's scheme looks like, for the preview beside the list (S15).
    static let steps: [String: [(String, String)]] = [
        "Trade by the book": [("From", "USDC on Solana"), ("Bridge", "Relay or 1Click — the cheaper"), ("Position", "long or short, up to 5×"),
                              ("Stop and take", "stop 1.5 ATR · take in parts"), ("Rules", "risk 1% of capital"), ("Second check", "checks the plan")],
        "Short on a pullback": [("Entry", "limit 2% above the market"), ("Position", "short oil · xyz exchange"), ("Stop and take", "by the book"),
                                ("Guardian", "breakeven after ½")],
        "Best rates": [("Free", "USDC on Solana"), ("Split", "best rates · ≤ 50% per protocol"), ("Deposit", "Jupiter Lend, Kamino"), ("Result", "a year’s yield in USDC")],
        "Where to keep it": [("Rates", "Jupiter Lend, Kamino, HLP, JitoSOL"), ("Conditions", "minimums, rent, lockups"), ("Advice", "at most half in one place")],
        "Every week": [("Buy", "SOL for 2 USDC via Jupiter"), ("Every", "week, while ihatecrypto runs"), ("Checks", "address, simulation, signature"), ("Warning", "when Solana runs short")],
        "Back to Solana": [("From", "Hyperliquid"), ("Bridge", "Relay"), ("To", "your Solana address"), ("Signature", "main key — the trading key can’t withdraw")],
        "Protect a position": [("Position", "open on Hyperliquid"), ("Stop", "to the entry — breakeven"), ("Result", "worst case ≈ $0 and fees")],
        "Stake SOL": [("From", "SOL on Solana"), ("Swap", "SOL → JitoSOL"), ("Earns", "the staking yield"), ("Exit", "swap back any time")],
        "Aave on Base": [("From", "USDC on Solana"), ("Bridge", "Relay to Base + a little gas"), ("Approve", "exactly the amount"), ("Supply", "Aave v3 · ≈ 4% a year")],
        "Price alert": [("Watch", "the mark price every 10–30 s"), ("Fire", "one notification at the level"), ("Then", "the alert is done")],
        "Buy a stock token": [("From", "USDC on Solana"), ("Bridge", "Relay → USDG on Robinhood Chain"), ("Swap", "Uniswap · Robinhood's registered token"), ("Hold", "SPCX, TSLA… in your wallet")],
        "Profit and loss": [("Trading", "Hyperliquid fills and funding"), ("Holdings", "every coin, cost from its buys"), ("Result", "dollars made or lost this week")],
        "What's moving": [("Markets", "Hyperliquid's coins and stocks"), ("Sorted", "by today's change"), ("Then", "pick one to chart or trade")],
        "Chart a coin": [("Price", "a week of SOL"), ("Facts", "high, low, change"), ("Then", "trade it or set an alert")],
        "Buy a memecoin": [("From", "USDC on Solana"), ("Swap", "Jupiter · a verified token"), ("Hold", "BONK in your wallet")],
        "Swap on Base": [("From", "USDC on Base"), ("Swap", "Uniswap · the best of v2, v3, v4"), ("Get", "ETH itself, not WETH")],
        "Move to Base": [("From", "USDC on Solana"), ("Bridge", "Relay · a few seconds"), ("To", "your own address on Base")],
        "Sweep dust": [("Find", "tokens under $5 on Base, Arbitrum, Polygon"), ("Sell", "each for USDC on its own network"), ("Result", "USDC instead of crumbs")],
        "Claim rewards": [("Check", "Merkl on Base, Arbitrum, Ethereum, Polygon"), ("Claim", "Morpho's, Aave's and others' rewards"), ("Keep", "they land in your wallet")],
        "Hyperliquid spot": [("Pay", "10 USDC — the book's minimum"), ("Buy", "HYPE on Hyperliquid's spot book"), ("Hold", "the coin itself, no leverage")],
        "Trade gold": [("Market", "gold · Hyperliquid's xyz exchange"), ("Position", "long, up to 5×"), ("Stop and take", "by the book")],
        "Make a multisig": [("Keys", "this Mac + a Ledger, a phone or a partner"), ("Rule", "a majority must sign each move"), ("Network", "Base unless you name others")],
    ]
    @State private var hovered: String?

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            list
            preview(hovered ?? Self.templates[0].title)
        }
        .padding(16)
    }

    private func preview(_ title: String) -> some View {
        let t = Self.templates.first { $0.title == title } ?? Self.templates[0]
        let steps = Self.steps[title] ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text("PREVIEW · \(title.uppercased())").font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
            Text("this is how the scheme will look").font(.ui(10)).foregroundStyle(.secondary)
            ForEach(steps.indices, id: \.self) { i in
                if i > 0 { Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).padding(.leading, 14) }
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(Color(hex: t.colors[i % t.colors.count])).frame(width: 6, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(steps[i].0.uppercased()).font(.ui(9, .heavy)).tracking(0.4).foregroundStyle(.secondary)
                        Text(steps[i].1).font(.ui(12, .semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(.fill.quaternary))
            }
            Text("Say just the asset and direction — ihatecrypto fills the rest from the rules.").font(.ui(10)).foregroundStyle(.secondary).padding(.top, 4)
        }
        .frame(width: 230, alignment: .topLeading)
        .animation(.snappy, value: hovered)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Plan templates").font(.ui(13, .bold))
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(150)), GridItem(.fixed(150))], spacing: 8) {
                    ForEach(Self.templates, id: \.title) { t in
                        Button { pick(t.phrase) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 3) {
                                    ForEach(t.colors.indices, id: \.self) { i in
                                        if i > 0 { Rectangle().fill(.tertiary).frame(width: 6, height: 2) }
                                        RoundedRectangle(cornerRadius: 3).fill(Color(hex: t.colors[i])).frame(width: 16, height: 11)
                                    }
                                }
                                Text(t.title).font(.ui(13, .semibold))
                                Text("«\(t.phrase)»").font(.ui(10)).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 14).fill(.fill.quaternary))
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(hovered == t.title ? Brand.accent : .clear, lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { hovered = t.title } }
                    }
                }
            }
            .frame(maxHeight: 440)
        }
    }
}

extension Workspace {
    /// Unrealized PnL of all open positions.
    var positionsPnl: Decimal { positions.reduce(0) { $0 + $1.unrealizedPnl } }
    /// Hyperliquid main account plus HIP-3 margin.
    /// Trading margin: the main perp balance and the HIP-3 exchanges.
    var hlMargin: Decimal? { hl.map { $0.accountValue + dexBalances.values.reduce(0) { $0 + $1.accountValue } } }
    /// Everything on Hyperliquid: margin and the HLP vault.
    var hlTotal: Decimal? { hlMargin.map { $0 + hlp.equity } }
    /// What Jupiter Lend holds of one coin («USDC», «SOL»), in that coin.
    func lent(_ coin: String) -> Decimal { lendDeposits.amount(of: coin) }
    /// Jupiter Lend in dollars, each coin at its price, as on the Solana card.
    var lendUSD: Decimal { lendDeposits.usd(coinPrice) }
}

/// «Take profit like the best investors»: the three styles as cards with what each pays; a click puts it in the plan.
struct TakeChoices: View {
    @Environment(Workspace.self) private var ws
    let choices: [TakeStyle]
    let risk: Decimal?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PICK HOW TO TAKE PROFIT").font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
            ForEach(choices, id: \.self) { style in
                Button { Task { await ws.chooseTake(style) } } label: {
                    HStack(spacing: 14) {
                        TakeSketch(style: style).frame(width: 96, height: 64)
                            .background(RoundedRectangle(cornerRadius: 12).fill(.fill.quaternary))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(style.title).font(.ui(15, .heavy))
                                if style == .partial {
                                    Text("Recommended").font(.ui(10, .bold)).foregroundStyle(Brand.onAccent)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(Capsule().fill(Brand.accent))
                                }
                            }
                            Text(style.detail).font(.ui(10)).foregroundStyle(.secondary)
                            Text(style.note).font(.ui(10)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(risk.map(style.payoff) ?? "").font(.ui(16, .heavy)).foregroundStyle(Brand.profit)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Brand.card))
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(style == .partial ? Brand.accent : Brand.cardBorder, lineWidth: style == .partial ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(HoverLift(radius: 20))
            }
            Text("The stop is the same in all three, only how the profit is taken changes.").font(.ui(10)).foregroundStyle(.secondary)
        }
    }
}

/// A tiny price path with the take lines of a style.
struct TakeSketch: View {
    let style: TakeStyle

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func y(_ v: CGFloat) -> CGFloat { h * v }
            var price = Path()
            let points: [CGPoint] = [CGPoint(x: 0, y: y(0.72)), CGPoint(x: w * 0.18, y: y(0.66)), CGPoint(x: w * 0.3, y: y(0.72)),
                                     CGPoint(x: w * 0.46, y: y(0.52)), CGPoint(x: w * 0.62, y: y(0.45)), CGPoint(x: w * 0.8, y: y(0.28)),
                                     CGPoint(x: w, y: style == .trend ? y(0.08) : y(0.2))]
            price.addLines(points)
            let dash = StrokeStyle(lineWidth: 1.5, dash: [3, 3])
            func line(_ v: CGFloat, _ color: Color, from x0: CGFloat = 0) {
                var p = Path(); p.move(to: CGPoint(x: x0, y: y(v))); p.addLine(to: CGPoint(x: w, y: y(v)))
                context.stroke(p, with: .color(color), style: dash)
            }
            line(0.9, Brand.loss)
            switch style {
            case .classic: line(0.2, Brand.profit)
            case .partial: line(0.52, Brand.profit.opacity(0.6)); line(0.2, Brand.profit)
            case .trend:
                line(0.52, Brand.profit.opacity(0.6))
                var trail = Path()
                trail.addLines([CGPoint(x: w * 0.46, y: y(0.8)), CGPoint(x: w * 0.62, y: y(0.8)), CGPoint(x: w * 0.62, y: y(0.62)),
                                CGPoint(x: w * 0.8, y: y(0.62)), CGPoint(x: w * 0.8, y: y(0.45)), CGPoint(x: w, y: y(0.45))])
                context.stroke(trail, with: .color(Brand.jevCursor), style: dash)
            }
            context.stroke(price, with: .color(Brand.accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .padding(6)
        .accessibilityHidden(true)
    }
}

/// An open position on the canvas: the price between its stop and takes, and what can be done with it.
struct PositionBoard: View {
    @Environment(Workspace.self) private var ws
    let position: HyperliquidAccount.Position
    @State private var confirmClose: String?

    var body: some View {
        let long = position.size > 0
        let triggers = ws.orders.filter { $0.coin == position.coin && $0.isTrigger }
        // The fixed stop, else the exchange's trailing one.
        let stop = (triggers.first { ($0.orderType ?? "").contains("Stop") && !($0.orderType ?? "").contains("Trailing") }
            ?? triggers.first { ($0.orderType ?? "").contains("Stop") })?.triggerPx
        let takes = triggers.filter { ($0.orderType ?? "").contains("Take") }.compactMap(\.triggerPx)
        let mark = ws.markets[position.coin]?.markPx
        VStack(alignment: .leading, spacing: 12) {
            Flow(spacing: 6) {
                ForEach([("breakeven", "Stop to breakeven", "move stop to breakeven", "shield.lefthalf.filled"), ("trail", "Trailing 2%", "trail 2%", "arrow.up.forward"),
                         ("half", "Close ½", "close half", "circle.lefthalf.filled"), ("close", "Close", "close", "xmark.circle")], id: \.0) { item in
                    Button {
                        switch item.0 {
                        case "breakeven": Task { await ws.manage(.stopToBreakeven, coin: position.coin) }
                        case "trail": Task { await ws.manage(.trail(2), coin: position.coin) }
                        default: confirmClose = item.2
                        }
                    } label: { Label(item.1, systemImage: item.3) }
                    .buttonStyle(.plain).font(.ui(12, .semibold))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 9).fill(item.0 == "breakeven" ? Brand.accent : Color.white.opacity(0.12)))
                    .foregroundStyle(item.0 == "close" ? Color(hex: 0xFF9C8F) : item.0 == "breakeven" ? Brand.onAccent : .white)
                }
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 13).fill(Color(hex: 0x0F1222)))
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    AssetBadge(coin: position.coin, size: 40, dark: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(long ? "Long" : "Short") \(IntentParser.pretty(position.coin))").font(.ui(17, .heavy))
                        Text("\(masked(Fmt.num(abs(position.size), maxFraction: 6))) at \(Fmt.price(position.entry))\(mark.map { " · now \(Fmt.price($0))" } ?? "")")
                            .font(.ui(10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(masked(signed(position.unrealizedPnl))).font(.ui(22, .heavy)).monospacedDigit()
                        .foregroundStyle(position.unrealizedPnl < 0 ? Brand.loss : Brand.profit)
                }
                PriceRuler(entry: position.entry, mark: mark, stop: stop, takes: takes)
                if let rules = ws.exitRules[position.coin] {
                    Label(rules.movedToBreakeven ? "Guardian: stop already at breakeven" : rules.breakevenAfterPartial ? "Guardian: stop to breakeven after the first half" : "Guardian is watching",
                          systemImage: "shield.lefthalf.filled").font(.ui(10)).foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 22).fill(Brand.card))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(hex: 0x0F6B5D), lineWidth: 2))
        }
        .confirmationDialog("\(confirmClose == "close" ? "Close" : "Close half of") \(IntentParser.pretty(position.coin)) at market?",
                            isPresented: Binding(get: { confirmClose != nil }, set: { if !$0 { confirmClose = nil } })) {
            Button(confirmClose == "close" ? "Close position" : "Close half", role: .destructive) {
                // This card's own position, never «the first one».
                let share: Decimal = confirmClose == "close" ? 1 : Decimal(string: "0.5")!
                Task { await ws.manage(.close(share), coin: position.coin) }
                confirmClose = nil
            }
        }
    }
}

/// Take, entry, now and stop on one line; green where the trade makes money, red where it loses.
struct PriceRuler: View {
    let entry: Decimal
    let mark: Decimal?
    let stop: Decimal?
    let takes: [Decimal]

    var body: some View {
        let values = ([entry, mark, stop].compactMap { $0 } + takes).map { NSDecimalNumber(decimal: $0).doubleValue }
        let low = (values.min() ?? 0), high = (values.max() ?? 1)
        let span = max(high - low, 0.0001)
        func x(_ d: Decimal, _ width: CGFloat) -> CGFloat { CGFloat((NSDecimalNumber(decimal: d).doubleValue - low) / span) * (width - 24) + 12 }
        return GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .topLeading) {
                Capsule().fill(.fill.tertiary).frame(height: 8).offset(y: 14)
                if let stop {
                    let a = min(x(entry, w), x(stop, w)), b = max(x(entry, w), x(stop, w))
                    Capsule().fill(Brand.loss.opacity(0.35)).frame(width: b - a, height: 8).offset(x: a, y: 14)
                }
                if let far = takes.max(by: { abs($0 - entry) < abs($1 - entry) }) {
                    let a = min(x(entry, w), x(far, w)), b = max(x(entry, w), x(far, w))
                    Capsule().fill(Brand.profit.opacity(0.35)).frame(width: b - a, height: 8).offset(x: a, y: 14)
                }
                if let mark { RoundedRectangle(cornerRadius: 2).fill(.primary).frame(width: 4, height: 26).offset(x: x(mark, w) - 2, y: 5) }
                let labels = placed([("entry \(Fmt.price(entry))", x(entry, w), Color.secondary)]
                                    + (stop.map { [("stop \(Fmt.price($0))", x($0, w), Brand.loss)] } ?? [])
                                    + takes.map { ("take \(Fmt.price($0))", x($0, w), Brand.profit) }, width: w)
                ForEach(labels.indices, id: \.self) { i in
                    Text(labels[i].text).font(.ui(10, .semibold)).foregroundStyle(labels[i].color).fixedSize()
                        .offset(x: labels[i].x, y: 30 + CGFloat(labels[i].row) * 14)
                }
            }
        }
        .frame(height: 76)
    }

    /// Labels sorted along the bar, each in the first row where it doesn't overlap the previous one, and never past
    /// either end of the bar: a label near an edge is pushed inside, so nothing leaves the card.
    /// The labels' own face (`Font.ui(10, .semibold)`), so the measured width is the drawn one; looked up once, not on
    /// every layout pass.
    private static let labelFont = BrandFonts.ready
        ? NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: "Onest", .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.semibold]]), size: 10) ?? .systemFont(ofSize: 10, weight: .semibold)
        : .systemFont(ofSize: 10, weight: .semibold)

    private func placed(_ items: [(text: String, x: CGFloat, color: Color)], width w: CGFloat) -> [(text: String, x: CGFloat, color: Color, row: Int)] {
        var ends: [CGFloat] = []
        return items.sorted { $0.x < $1.x }.map { item in
            let width = ceil((item.text as NSString).size(withAttributes: [.font: Self.labelFont]).width)
            let start = min(max(0, item.x - width / 2), max(0, w - width))
            let row = ends.firstIndex { $0 + 6 < start } ?? ends.count
            if row == ends.count { ends.append(start + width) } else { ends[row] = start + width }
            return (item.text, start, item.color, row)
        }
    }
}

/// Where money earns most: one bubble per place, bigger for a higher rate, in the protocol's colors.
struct YieldBubbles: View {
    @Environment(Workspace.self) private var ws
    let options: [Yields.Option]

    var body: some View {
        let top = options.map(\.apy).max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            Text("RATES NOW · TAP TO PUT THE PHRASE IN THE CHAT").font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(Array(options.prefix(8).enumerated()), id: \.offset) { _, o in
                    let size = 96 + 70 * CGFloat(NSDecimalNumber(decimal: o.apy / max(top, 0.0001)).doubleValue)
                    Button { if let how = o.how { ws.suggest(how) } } label: {
                        VStack(spacing: 3) {
                            TokenLogo(name: logo(o.place), size: 26)
                            Text("\(Fmt.num(o.apy.rounded(2, .plain)))%").font(.ui(size > 140 ? 24 : 19, .heavy)).monospacedDigit()
                            Text(o.place).font(.ui(11, .semibold)).lineLimit(1)
                            Text(o.asset).font(.ui(10)).opacity(0.8)
                        }
                        .foregroundStyle(ink(o.place))
                        .frame(width: size, height: size)
                        .background(Circle().fill(fill(o.place)))
                        .overlay(Circle().strokeBorder(o.how == nil ? Brand.dots : .clear, style: StrokeStyle(lineWidth: 2, dash: [5, 4])))
                        .modifier(HoverLift(radius: size / 2, enabled: o.how != nil))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .help(o.note)
                }
            }
            Text("Tip: don’t keep everything in one protocol — say “spread USDC across the best rates”.").font(.ui(10)).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 22).fill(Brand.card))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Brand.cardBorder))
    }

    private func logo(_ place: String) -> String { Workspace.logo(for: place) }
    private func fill(_ place: String) -> Color {
        if place.contains("Jupiter") { return Color(hex: 0x131D27) }
        if place.contains("Kamino") { return Color(hex: 0x082A56) }
        if place.contains("Jito") { return Color(hex: 0x1F9D6A) }
        if place.contains("HLP") { return Brand.hl }
        return Brand.solanaTint
    }
    private func ink(_ place: String) -> Color {
        if place.contains("Jupiter") { return Color(hex: 0xC7F284) }
        if place.contains("HLP") { return Brand.hlMint }
        return place.contains("Kamino") || place.contains("Jito") ? .white : .primary
    }
}

/// «Spread USDC across the best rates»: the free money, where each slice goes, what was skipped and why.
struct AllocationBoard: View {
    @Environment(Workspace.self) private var ws
    let preview: AllocationPreview

    private var unit: String { preview.asset }
    private func amount(_ d: Decimal) -> String { Fmt.num(d, maxFraction: unit == "SOL" ? 6 : 2) + " " + unit }

    /// The spread as route cards: what it takes from each network, the straight moves between them, then into each place
    /// with its rate; what's skipped and why under them.
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RouteCards(steps: steps, build: true)
            ForEach(preview.skipped, id: \.place) { s in
                Label("\(s.place) · \(Fmt.num(s.apy.rounded(2, .plain)))% — skipped: \(s.reason)", systemImage: "minus.circle")
                    .font(.ui(10)).foregroundStyle(.secondary)
            }
        }
    }

    private var steps: [ActivityBubble] { ws.allocationBubbles(preview) }
}

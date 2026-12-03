import Foundation
@testable import IhatecryptoCore
import Testing

private let sol = SpotAsset.all[0]

@Test func jupiterLimitReadsTheRouterFormAndPlainWords() {
    #expect(WalletCommand.parse("Jupiter limit buy SOL at 120 for 10 USDC") == .jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: nil))
    #expect(WalletCommand.parse("Jupiter limit sell 0.5 SOL at 200 for 3 days") == .jupiterLimit(sell: true, asset: sol, price: 200, amount: Decimal(string: "0.5")!, days: 3))
    #expect(WalletCommand.parse("limit buy SOL at 120 for 10 USDC via Jupiter") == .jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: nil))
    // In Russian, as typed.
    #expect(WalletCommand.parse("лимитка через джупитер: купи SOL по 120 на 10 USDC") == .jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: nil))
    #expect(WalletCommand.parse("лимитка на юпитере: продай 0.5 SOL по 200") == .jupiterLimit(sell: true, asset: sol, price: 200, amount: Decimal(string: "0.5")!, days: nil))
    // BTC on Jupiter is cbBTC; a coin by ticker waits for the app to look it up.
    #expect(WalletCommand.parse("Jupiter limit buy BTC at 90000 for 10 USDC") == .jupiterLimit(sell: false, asset: .cbBTC, price: 90000, amount: 10, days: nil))
    #expect(WalletCommand.parse("Jupiter limit buy BONK at 0.00002 for 6 USDC") == .jupiterLimit(sell: false, asset: .bySymbol("BONK"), price: Decimal(string: "0.00002")!, amount: 6, days: nil))
    // Not on Solana, or NEAR: Jupiter can't, nothing is guessed.
    #expect(WalletCommand.parse("Jupiter limit buy ETH on base at 3000 for 10 USDC") == nil)
    #expect(WalletCommand.parse("Jupiter limit sell 5 NEAR at 3") == nil)
    // Without Jupiter named, the order stays 1Click's.
    #expect(WalletCommand.parse("limit buy SOL at 120 for 10 USDC") == .limitOrder(sell: false, coin: "SOL", on: "solana", price: 120, amount: 10, usdcOn: "solana", days: nil))
}

@Test func jupiterLimitSummaryParsesBack() {
    for c: WalletCommand in [.jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: nil),
                             .jupiterLimit(sell: true, asset: sol, price: Decimal(string: "200.5")!, amount: Decimal(string: "0.25")!, days: 3),
                             .jupiterLimit(sell: false, asset: .cbBTC, price: 90000, amount: 10, days: 14)] {
        #expect(WalletCommand.parse(c.summary) == c, "\(c.summary)")
    }
    // The two venues of one order turn into each other.
    let oneClick = WalletCommand.limitOrder(sell: false, coin: "SOL", on: "solana", price: 120, amount: 10, usdcOn: "solana", days: 3)
    #expect(oneClick.onJupiter == .jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: 3))
    #expect(oneClick.onJupiter?.oneClickOrder == oneClick)
    #expect(WalletCommand.limitOrder(sell: true, coin: "NEAR", on: "near", price: 3, amount: 5, usdcOn: "solana", days: nil).onJupiter == nil)
    #expect(WalletCommand.limitOrder(sell: false, coin: "SOL", on: "solana", price: 120, amount: 10, usdcOn: "base", days: nil).onJupiter == nil)
}

@Test func aLadderIsOneOrderPerPriceWithTheMoneySplit() {
    #expect(WalletCommand.ladder("limit buy SOL at 120, 115, 110 for 30 USDC") == [
        "limit buy SOL on solana at 120 for 10 USDC on solana", "limit buy SOL on solana at 115 for 10 USDC on solana",
        "limit buy SOL on solana at 110 for 10 USDC on solana"])
    // What rounding leaves goes on the last rung: the total stays the total.
    #expect(WalletCommand.ladder("limit buy SOL at 120/115/110 for 10 USDC") == [
        "limit buy SOL on solana at 120 for 3.33 USDC on solana", "limit buy SOL on solana at 115 for 3.33 USDC on solana",
        "limit buy SOL on solana at 110 for 3.34 USDC on solana"])
    #expect(WalletCommand.ladder("Jupiter limit sell 3 SOL at 200, 210 and 220") == [
        "Jupiter limit sell 1 SOL at 200", "Jupiter limit sell 1 SOL at 210", "Jupiter limit sell 1 SOL at 220"])
    #expect(WalletCommand.ladder("limit buy SOL at 120, 115 for 20 USDC for 3 days")?.first == "limit buy SOL on solana at 120 for 10 USDC on solana for 3 days")
    // As typed, without the model: «лесенкой» is a limit order.
    #expect(WalletCommand.ladder("купи SOL лесенкой по 60/55 на 0.3$") == ["limit buy SOL on solana at 60 for 0.15 USDC on solana", "limit buy SOL on solana at 55 for 0.15 USDC on solana"])
    #expect(WalletCommand.ladder("ladder buy SOL at 60, 55 for 20 USDC")?.count == 2)
    #expect(WalletCommand.ladder("продай 0.2 SOL лесенкой по 300/310") == ["limit sell 0.1 SOL on solana at 300 for USDC on solana", "limit sell 0.1 SOL on solana at 310 for USDC on solana"])
    // A decimal comma or a thousands comma is one price, not two.
    #expect(WalletCommand.ladder("limit buy SOL at 120,5 for 10 USDC") == nil)
    #expect(WalletCommand.ladder("limit sell 0.01 BTC at 105,500") == nil)
    // One price, a repeated price, or no limit order: not a ladder.
    #expect(WalletCommand.ladder("limit buy SOL at 120 for 30 USDC") == nil)
    #expect(WalletCommand.ladder("limit buy SOL at 120, 120 for 30 USDC") == nil)
    #expect(WalletCommand.ladder("buy SOL for 30 USDC") == nil)
    #expect(WalletCommand.ladder("long SOL at 120, 115 risk $5") == nil)
}

@Test func jupiterLimitIsItsOwnModule() {
    // A new switch: off on a Mac that knew the modules before it, until the user turns it on.
    var m = Modules(choices: [:], known: Set(Modules.allIDs.filter { $0 != "protocol.jupiterLimit" }))
    let order = WalletCommand.jupiterLimit(sell: false, asset: sol, price: 120, amount: 10, days: nil)
    #expect(m.refusal(order)?.contains("Jupiter limit orders") == true)
    m.set(.jupiterLimit, true)
    #expect(m.refusal(order) == nil)
    m.set(.solana, false)
    #expect(m.refusal(order) != nil)
}

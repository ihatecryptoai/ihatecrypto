import Foundation
@testable import IhatecryptoCore
import Testing

/// Native bitcoin is asked for with the Bitcoin network named, in English and Russian; plain «buy BTC» stays cbBTC on Solana.
@Test func nativeBitcoinCommandsParse() {
    let d = { Decimal(string: $0)! }
    // Buys name dollars, never coins.
    #expect(WalletCommand.parse("buy BTC on bitcoin for 50 USDC") == .buyBitcoin(usdc: 50))
    #expect(WalletCommand.parse("buy native BTC for 20 USDC") == .buyBitcoin(usdc: 20))
    #expect(WalletCommand.parse("купи настоящий биткоин на 50$") == .buyBitcoin(usdc: 50))
    #expect(WalletCommand.parse("купи BTC на мой биткоин-адрес на 30 долларов") == .buyBitcoin(usdc: 30))
    #expect(WalletCommand.parse("купи нативный биткоин") == .buyBitcoin(usdc: nil))
    #expect(WalletCommand.parse("купи нативный биткоин")?.amountQuestion != nil)
    // Sales name coins, or all; dollars name no count.
    #expect(WalletCommand.parse("sell 0.001 BTC on bitcoin") == .sellBitcoin(amount: d("0.001")))
    #expect(WalletCommand.parse("sell all BTC on bitcoin") == .sellBitcoin(amount: nil))
    #expect(WalletCommand.parse("продай 0,0005 биткоина с биткоин-кошелька") == .sellBitcoin(amount: d("0.0005")))
    #expect(WalletCommand.parse("продай весь настоящий биткоин") == .sellBitcoin(amount: nil))
    #expect(WalletCommand.parse("продай настоящий биткоин на 50$") == nil)
    // A share or an English count is never «all of it».
    #expect(WalletCommand.parse("sell 0.5 bitcoin on the bitcoin network") == .sellBitcoin(amount: d("0.5")))
    for share in ["sell half my BTC on bitcoin", "sell 50% of BTC on bitcoin", "продай половину биткоина с биткоин-адреса"] {
        #expect(WalletCommand.parse(share) == nil, "\(share)")
    }
    // Coins after «на» aren't dollars.
    #expect(WalletCommand.parse("купи настоящий биткоин на 100 битков") == .buyBitcoin(usdc: nil))
    #expect(WalletCommand.parse("buy native BTC for 1000 btc") == .buyBitcoin(usdc: nil))
    // The own address.
    #expect(WalletCommand.parse("receive BTC on bitcoin") == .receiveBitcoin(amount: nil))
    #expect(WalletCommand.parse("my bitcoin address") == .receiveBitcoin(amount: nil))
    #expect(WalletCommand.parse("мой биткоин адрес") == .receiveBitcoin(amount: nil))
    #expect(WalletCommand.parse("получи 0.01 BTC с биткоина") == .receiveBitcoin(amount: d("0.01")))
    // 1Click's deposit address when it's asked for as USDC.
    #expect(WalletCommand.parse("receive 0.01 BTC from bitcoin as USDC on Solana") == .receiveAcross(network: "bitcoin", token: "BTC", amount: d("0.01")))
    // Plain BTC stays cbBTC on Solana.
    #expect(WalletCommand.parse("buy BTC for 50 USDC") == .buy(SpotAsset.bySymbol("BTC"), usdc: 50))
    #expect(WalletCommand.parse("купи биткоин на 50$") == .buy(SpotAsset.bySymbol("BTC"), usdc: 50))
    // Sends stay sends to a saved name, «my» notwithstanding.
    #expect(WalletCommand.parse("send 0.001 BTC on bitcoin to Binance") == .sendToken(name: "Binance", token: "BTC", amount: d("0.001"), network: "bitcoin"))
    #expect(WalletCommand.parse("send all my BTC on bitcoin to Mom") == .sendToken(name: "Mom", token: "BTC", amount: nil, network: "bitcoin"))
    #expect(WalletCommand.parse("отправь 0.001 BTC в сети биткоин на Binance") == .sendToken(name: "Binance", token: "BTC", amount: d("0.001"), network: "bitcoin"))
    // A send from the wallet's own bitcoin reads back as the BTC send it came from, drawn again with the bitcoin there.
    #expect(WalletCommand.parse(WalletCommand.sendBitcoin(name: "Binance", amount: d("0.0001")).summary)
            == .sendToken(name: "Binance", token: "BTC", amount: d("0.0001"), network: "bitcoin"))
    #expect(WalletCommand.parse(WalletCommand.sendBitcoin(name: "Mom", amount: nil).summary) == .sendToken(name: "Mom", token: "BTC", amount: nil, network: "bitcoin"))
    // Every form reads back as itself.
    for c in [WalletCommand.buyBitcoin(usdc: 50), .sellBitcoin(amount: d("0.00012345")), .sellBitcoin(amount: nil),
              .receiveBitcoin(amount: nil), .receiveBitcoin(amount: d("0.01"))] {
        #expect(WalletCommand.parse(c.summary) == c, "\(c.summary)")
    }
}

/// Bitcoin is a network of its own in Settings › Modules: a buy needs it and 1Click; a send to a saved Bitcoin address
/// is never refused here (it goes as USDC through 1Click when the switch is off).
@Test func bitcoinIsAModuleNetwork() {
    #expect(ModuleNetwork(place: "bitcoin") == .bitcoin && ModuleNetwork.bitcoin.logo == "btc")
    let off = Modules(stored: "network.bitcoin=0", known: nil)
    #expect(off.refusal(.buyBitcoin(usdc: 10), ru: false) != nil)
    // Receiving goes through 1Click with the switch off, as before Bitcoin had an address (prepareReceiveBitcoin).
    #expect(off.refusal(.receiveBitcoin(amount: nil), ru: false) == nil)
    #expect(off.refusal(.sendBitcoin(name: "Binance", amount: 1), ru: false) != nil)
    #expect(off.refusal(.sendToken(name: "Binance", token: "BTC", amount: 1, network: "bitcoin"), ru: false) == nil)
    let on = Modules(stored: "network.bitcoin=1", known: nil)
    #expect(on.refusal(.buyBitcoin(usdc: 10), ru: false) == nil)
}

/// «ускорь биткоин перевод»: the wallet's own waiting send again at a higher fee, never a new move of money.
@Test func speedingUpABitcoinSend() {
    let id = String(repeating: "ab", count: 32)
    for text in ["speed up my bitcoin send", "speed up the bitcoin send", "ускорь биткоин перевод", "ускорь отправку биткоина",
                 "транзакция биткоина зависла, подними комиссию"] {
        #expect(WalletCommand.parse(text) == .bumpBitcoin(txid: nil), "\(text)")
    }
    #expect(WalletCommand.parse("speed up the bitcoin send \(id)") == .bumpBitcoin(txid: id))
    #expect(WalletCommand.parse(WalletCommand.bumpBitcoin(txid: id).summary) == .bumpBitcoin(txid: id))
    #expect(WalletCommand.parse(WalletCommand.bumpBitcoin(txid: nil).summary) == .bumpBitcoin(txid: nil))
    // Not a speed-up: a buy, a send, a plan.
    #expect(WalletCommand.parse("buy BTC on bitcoin for 50 USDC") == .buyBitcoin(usdc: 50))
    #expect(Modules(stored: "network.bitcoin=0", known: nil).refusal(.bumpBitcoin(txid: nil), ru: false) != nil)
}

/// Plain «buy BTC» stays the coin the app asks about (Workspace.askWhichBitcoin); cbBTC by name is Coinbase's token on
/// Solana, the same mint, and reads back to itself, so its card's edits and the choice card keep it.
@Test func cbBTCByNameIsItsOwnCoin() {
    #expect(WalletCommand.parse("buy BTC for 10 USDC") == .buy(SpotAsset.all[1], usdc: 10))
    #expect(WalletCommand.parse("купи биткоин на 10$") == .buy(SpotAsset.all[1], usdc: 10))
    #expect(WalletCommand.parse("buy cbBTC for 10 USDC") == .buy(.cbBTC, usdc: 10))
    #expect(WalletCommand.parse("купи cbBTC на 10$") == .buy(.cbBTC, usdc: 10))
    #expect(SpotAsset.cbBTC.mint == SpotAsset.all[1].mint && SpotAsset.cbBTC.verified)
    #expect(WalletCommand.parse("sell 0.001 cbBTC") == .sell(.cbBTC, amount: Decimal(string: "0.001")!))
    #expect(Schedule(symbol: "cbBTC", usdc: 10, days: 7, next: Date()).asset == .cbBTC)
    for c in [WalletCommand.buy(.cbBTC, usdc: 10), .sell(.cbBTC, amount: Decimal(string: "0.001")!), .buyBitcoin(usdc: 25)] { #expect(WalletCommand.parse(c.summary) == c, "\(c.summary)") }
}

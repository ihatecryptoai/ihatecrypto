import Foundation
@testable import IhatecryptoCore
import Testing

/// «купи BTC, ETH и SOL на 300$ поровну»: one sum split over several coins, as one chain of buys (the owner, 2026-11-21).
@Suite struct BasketTests {
    func buy(_ text: String) -> (Basket, Decimal)? {
        if case .buy(let b, let usdc)? = Basket.read(text) { return (b, usdc) }
        return nil
    }

    @Test func evenlyInEnglishAndRussian() throws {
        for text in ["buy BTC, ETH and SOL for 300 USDC evenly", "купи BTC, ETH и SOL на 300$ поровну", "купи биткоин, эфир и солану на 300 долларов",
                     "buy btc, eth and sol for $300"] {
            let (b, usdc) = try #require(buy(text), "\(text)")
            #expect(usdc == 300)
            #expect(b.steps(usdc) == ["buy BTC for 100 USDC", "buy ETH for 100 USDC", "buy SOL for 100 USDC"], "\(text)")
        }
    }

    @Test func sharesBySlashPercentAndEach() throws {
        let (b, usdc) = try #require(buy("купи биткоин, эфир и солану на 300$ 40/30/30"))
        #expect(b.steps(usdc) == ["buy BTC for 120 USDC", "buy ETH for 90 USDC", "buy SOL for 90 USDC"])
        // Proportions: «2/1/1» of 100.
        #expect(try #require(buy("buy BTC, ETH and SOL for 100 USDC 2/1/1")).0.amounts(100) == [50, 25, 25])
        // A coin without a percent takes what's left.
        let (p, total) = try #require(buy("buy BTC 50%, ETH 30% and SOL for 100 USDC"))
        #expect(p.amounts(total) == [50, 30, 20])
        // «по 50$» is per coin.
        let (e, sum) = try #require(buy("купи по 50$ BTC и SOL"))
        #expect(sum == 100 && e.amounts(sum) == [50, 50])
        // The cents add up to the sum.
        let (third, t) = try #require(buy("buy BTC, ETH and SOL for 100 USDC evenly"))
        #expect(third.amounts(t) == [Decimal(string: "33.33")!, Decimal(string: "33.33")!, Decimal(string: "33.34")!])
    }

    @Test func networksAndRealBitcoin() throws {
        let (b, usdc) = try #require(buy("купи настоящий биткоин и SOL на 100$ поровну"))
        #expect(b.steps(usdc) == ["buy BTC on bitcoin for 50 USDC", "buy SOL for 50 USDC"])
        let (n, x) = try #require(buy("buy ETH on base, BONK and SOL for 30 USDC evenly"))
        #expect(n.steps(x) == ["swap 10 USDC for ETH on base", "buy BONK on solana for 10 USDC", "buy SOL for 10 USDC"])
        // Every step is a form the buy parser takes.
        for step in b.steps(usdc) + n.steps(x) { #expect(WalletCommand.parse(step) != nil, "\(step)") }
    }

    @Test func notABasket() {
        for text in ["buy SOL for 5 USDC", "buy SOL for 5 USDC every week", "buy ETH on base for 10 USDC from solana",
                     "buy BTC for 100 USDC then buy ETH for 50 USDC", "rebalance USDC", "купи BTC на 100$ и ETH на 50$",
                     "buy Apple and Tesla stock for 10 USDC", "sell BTC and ETH", "every monday: buy BTC, ETH and SOL for 50 USDC",
                     "buy BTC on bitcoin for 50 USDC", "купи эфира на 10$ на арбитруме"] {
            #expect(Basket.read(text) == nil, "\(text)")
        }
    }

    @Test func whatCantBeDoneIsSaid() throws {
        #expect(Basket.read("buy BTC, ETH and SOL for 300 USDC 50/50") == .problem(.counts(coins: 3, shares: 2)))
        #expect(Basket.read("buy BTC 60%, ETH 60% for 10 USDC") == .problem(.over(120)))
        #expect(Basket.read("купи BTC и ETH") == .problem(.howMuch(["BTC", "ETH"])))
        #expect(Basket.Trouble.counts(coins: 3, shares: 2).english.contains("34/33/33"))
        // A coin left with nothing is said, never bought «for 0 USDC».
        #expect(Basket.read("buy BTC 60%, ETH 40% and SOL for 300 USDC") == .problem(.zero("SOL")))
        #expect(Basket.read("buy BTC, ETH and SOL for 300 USDC 100/0/0") == .problem(.zero("ETH")))
        // «0/0» aims at nothing: said, never «sell everything».
        #expect(Basket.read("rebalance BTC and SOL 0/0") == .problem(.notHundred(0)))
        #expect(Basket.read("верни доли 0/0") == .problem(.notHundred(0)))
        // A coin out of the basket is sold whole in the form that spends what's there when it runs.
        let out = Basket(coins: [.init("SOL"), .init("BTC")], shares: [0, 100])
        #expect(out.rebalance(held: [(1, 100), (0, 60_000)]).first == "sell all SOL")
        if case .sell(let a, nil)? = WalletCommand.parse("sell all SOL") { #expect(a.symbol == "SOL") } else { Issue.record("sell all SOL") }
        // NEAR is the NEAR account's own: bought, sold whole and counted there.
        let (near, x) = try #require(buy("buy NEAR and SOL for 20 USDC evenly"))
        #expect(near.steps(x) == ["buy NEAR for 10 USDC", "buy SOL for 10 USDC"] && near.coins[0].sellAll == "sell NEAR" && near.coins[0].label == "NEAR")
        // A rebalance may sell a coin whole.
        #expect(Basket.read("rebalance BTC and SOL 0/100") == .rebalance(coins: [.init("BTC"), .init("SOL")], shares: [0, 100]))
    }

    @Test func onRepeat() throws {
        let form = try #require(Basket.asSchedule("buy BTC, ETH and SOL for 50 USDC every monday"))
        #expect(form == "every monday: buy BTC, ETH and SOL for 50 USDC")
        let task = try #require(ScheduledTask.parse(form))
        #expect(task.steps.count == 3 && task.steps.allSatisfy { $0.hasPrefix("buy ") && $0.contains("USDC") })
        // One coin's recurring buy keeps its own form.
        #expect(Basket.asSchedule("buy SOL for 5 USDC every week") == nil)
        // The repeat anywhere, «each», a day of the month, Russian.
        #expect(Basket.asSchedule("buy BTC, ETH and SOL for 50 USDC every month on the 1st") == "every month on the 1st: buy BTC, ETH and SOL for 50 USDC")
        #expect(Basket.asSchedule("buy BTC, ETH and SOL for 50 USDC each week 40/30/30") == "every week: buy BTC, ETH and SOL for 50 USDC 40/30/30")
        let ru = try #require(Basket.asSchedule("купи BTC, ETH и SOL на 50$ каждую неделю"))
        #expect(ru == "every week: купи BTC, ETH и SOL на 50$")
        #expect(try #require(ScheduledTask.parse(ru)).steps.count == 3)
        #expect(Basket.asSchedule("купи BTC и SOL на 20$ каждый понедельник поровну") == "every monday: купи BTC и SOL на 20$ поровну")
        // «each week» is never «50 per coin», and a repeat the schedule can't read is asked, never bought now.
        guard case .problem(.howOften)? = Basket.read("buy BTC, ETH and SOL for 50 USDC each week") else { Issue.record("each week"); return }
        guard case .problem(.howOften)? = Basket.read("купи BTC и SOL на 20$ ежедневно") else { Issue.record("ежедневно"); return }
    }

    @Test func rebalance() throws {

        guard case .rebalance(let coins, let shares)? = Basket.read("rebalance BTC, ETH and SOL 40/30/30") else { Issue.record("not read"); return }
        #expect(coins?.map(\.symbol) == ["BTC", "ETH", "SOL"] && shares == [40, 30, 30])
        guard case .rebalance(nil, let back)? = Basket.read("верни доли 40/30/30") else { Issue.record("not read"); return }
        #expect(back == [40, 30, 30])
        guard case .rebalance(nil, nil)? = Basket.read("rebalance my basket") else { Issue.record("not read"); return }
        // BTC $60 of $100 against 40 %: sell $20 of it; ETH and SOL each $10 under: buys, 1 % less for the swaps' costs.
        let b = Basket(coins: [.init("BTC"), .init("ETH"), .init("SOL")], shares: [40, 30, 30])
        let held: [(amount: Decimal, price: Decimal)] = [(Decimal(string: "0.001")!, 60_000), (Decimal(string: "0.01")!, 2_000), (Decimal(string: "0.1")!, 200)]
        #expect(b.rebalance(held: held) == ["sell 0.00033333 BTC", "buy ETH for 9.9 USDC", "buy SOL for 9.9 USDC"])
        #expect(b.now(held) == "BTC 60% · ETH 20% · SOL 20%")
        // Shares that don't add up are said, never made even.
        guard case .problem(.notHundred(95))? = Basket.read("rebalance BTC 80%, ETH 10%, SOL 5%") else { Issue.record("95%"); return }
        // Fewer shares than coins never reach past the end.
        #expect(Basket(coins: [.init("BTC"), .init("ETH"), .init("SOL")], shares: [50, 50]).rebalance(held: held).isEmpty)
        // A rebalance is never a step of a chain, a schedule or an alert.
        #expect(Basket.isRebalance("rebalance my basket") && Basket.isRebalance("верни доли 40/30/30") && !Basket.isRebalance("rebalance USDC"))
        guard case .problem(.alone)? = Basket.read("rebalance my basket every month") else { Issue.record("on repeat"); return }
        // Within a dollar: nothing.
        #expect(b.rebalance(held: [(Decimal(string: "0.000665")!, 60_000), (Decimal(string: "0.015")!, 2_000), (Decimal(string: "0.15")!, 200)]).isEmpty)
    }
}

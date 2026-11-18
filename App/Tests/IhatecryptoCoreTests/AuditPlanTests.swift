import Foundation
@testable import IhatecryptoCore
import Testing

// The 2026-11-18 money-loss audit: a TWAP's liquidation is counted from its worst entry, as its loss is.

@Suite struct AuditPlanTests {
    private let eth = Market(name: "ETH", markPx: 3000, szDecimals: 4, maxLeverage: 20, index: 0)
    private func d(_ s: String) -> Decimal { Decimal(string: s)! }

    /// 10× on a market of 20× at most liquidates 7.69% from the entry. A 7% stop is before that for one order. A TWAP's
    /// parts may fill 3% worse, and from there liquidation comes at 4.9% under the first price: before the stop.
    @Test func aTwapsLiquidationCountsItsWorstEntry() throws {
        let one = try #require(IntentParser.apply("long ETH risk $50 stop 7% leverage 10x", to: TradeIntent(), markets: ["ETH"]))
        let single = Plan.evaluate(one, market: eth)
        let k = (d("0.1") - d("0.025")) / (1 - d("0.025"))   // (1 / leverage − maintenance) / (1 − maintenance)
        #expect(single.problem == nil && single.sizing?.liquidationPrice == 3000 * (1 - k))

        let twap = try #require(IntentParser.apply("long ETH risk $50 stop 7% over 30 min leverage 10x", to: TradeIntent(), markets: ["ETH"]))
        #expect(twap.twapMinutes == 30)
        let e = Plan.evaluate(twap, market: eth)
        let s = try #require(e.sizing)
        #expect(s.liquidationPrice == 3000 * d("1.03") * (1 - k) && s.liquidationPrice > s.stopPrice && s.stopPrice == 2790)
        #expect(e.problem?.hasPrefix("Liquidation (") == true && e.problem?.contains("with its parts filled 3% worse) comes before the stop") == true, "\(e.problem ?? "none")")

        // Lower leverage puts liquidation back beyond the stop, and the card says what the figure counts.
        let lower = try #require(IntentParser.apply("long ETH risk $50 stop 7% over 30 min leverage 5x", to: TradeIntent(), markets: ["ETH"]))
        let ok = Plan.evaluate(lower, market: eth)
        #expect(ok.problem == nil && ok.sizing.map { $0.liquidationPrice < $0.stopPrice } == true)
        var live = Live()
        live.market = eth
        #expect(Plan.position(lower, ok, live).lines.contains { $0.hasPrefix("Liquidation ≈ ") && $0.hasSuffix(" if its parts fill 3% worse, isolated margin.") })
        #expect(Plan.position(one, single, live).lines.contains { $0.hasPrefix("Liquidation ≈ ") && $0.hasSuffix(", isolated margin.") && !$0.contains("3% worse") })

        // The rule that warns of a liquidation near the stop names the same figure with the same words.
        let near = try #require(IntentParser.apply("long ETH risk $50 stop 5% over 30 min leverage 7x", to: TradeIntent(), markets: ["ETH"]))
        let nearPlan = Plan.evaluate(near, market: eth)
        let nearSizing = try #require(nearPlan.sizing)
        #expect(nearPlan.problem == nil)
        let advice = RiskRules.check(near, nearSizing, market: eth, equity: 100_000, policy: RiskPolicy())
        #expect(advice.contains { $0.text.hasPrefix("Liquidation (") && $0.text.contains(", if its parts fill 3% worse) is less than two stops from entry") }, "\(advice.map(\.text))")
        let plain = try #require(IntentParser.apply("long ETH risk $50 stop 4% leverage 15x", to: TradeIntent(), markets: ["ETH"]))
        let plainSizing = try #require(Plan.evaluate(plain, market: eth).sizing)
        let plainAdvice = RiskRules.check(plain, plainSizing, market: eth, equity: 100_000, policy: RiskPolicy())
        #expect(plainAdvice.contains { $0.text.hasPrefix("Liquidation (") && $0.text.contains(") is less than two stops from entry") && !$0.text.contains("3% worse") }, "\(plainAdvice.map(\.text))")

        // A short's worst entry is lower, and its liquidation with it.
        let short = try #require(IntentParser.apply("short ETH risk $50 stop 7% over 30 min leverage 5x", to: TradeIntent(), markets: ["ETH"]))
        let shortPlan = try #require(Plan.evaluate(short, market: eth).sizing)
        let up = (d("0.2") - d("0.025")) / (1 + d("0.025"))
        #expect(shortPlan.liquidationPrice == 3000 * d("0.97") * (1 + up))
    }
}

import Foundation
import IhatecryptoCore
@testable import IhatecryptoApp
import Testing

/// The P/L board's −$4.29 beside the portfolio line's −$1.05 for the same week, with nothing saying why (every design
/// review): the change is shown as the portfolio line's part plus the rest, so the two numbers add up on the board.
@Suite struct PnLSplitTests {
    let signed: (Decimal) -> String = { ($0 < 0 ? "−$" : "+$") + NSDecimalNumber(decimal: abs($0)).stringValue }

    @Test func theChangeIsThePortfolioLinePlusTheRest() {
        let text = PnLBoard.portfolioSplit(change: Decimal(string: "-4.29")!, prices: Decimal(string: "-1.05")!, flows: 0, signed: signed)
        #expect(text == "−$1.05 prices (the portfolio's line) + −$3.24 trading, fees and yield")
        // Money moved in or out is left out of both, and said.
        let moved = PnLBoard.portfolioSplit(change: Decimal(string: "-4.29")!, prices: Decimal(string: "-1.05")!, flows: Decimal(string: "6.95")!, signed: signed)
        #expect(moved.hasSuffix(" · without +$6.95 you moved in or out"))
        // No history for the prices' part yet: what the change holds, in words.
        #expect(PnLBoard.portfolioSplit(change: 1, prices: nil, flows: 0, signed: signed) == "prices, trading, fees and yield")
        #expect(!text.contains(";") && !text.contains("…"))
        // In whole cents: −4.296 shows as −4.30, so the parts are −1.05 and −3.25, not −3.24.
        #expect(PnLBoard.portfolioSplit(change: Decimal(string: "-4.296")!, prices: Decimal(string: "-1.054")!, flows: 0, signed: signed)
                == "−$1.05 prices (the portfolio's line) + −$3.25 trading, fees and yield")
    }

    /// The prices part comes from the line taken with the change, and only when that line starts where the change does.
    @Test func thePricesPartStartsWhereTheChangeDoes() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let line = [EquityPoint(at: t0, usd: 2), EquityPoint(at: t0.addingTimeInterval(600), usd: 1.5), EquityPoint(at: t0.addingTimeInterval(1200), usd: Decimal(string: "0.95")!)]
        #expect(Workspace.pricesChange(line, since: t0) == Decimal(string: "-1.05")!)
        // Points before the P/L was counted: the line starts 10 minutes after the change, so no split.
        #expect(Workspace.pricesChange(Array(line.dropFirst()), since: t0) == nil)
        #expect(Workspace.pricesChange([line[0]], since: t0) == nil)
    }

    /// Points kept before 2026-12-05 held the risk rules' equity (no SOL, ETH or BTC): beside a point of everything held,
    /// 150 USDC swapped into BTC read as −$150. Only whole points of this wallet count, then the value now.
    @Test func theChangeCountsOnlyPointsOfEverythingHeld() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let history = [EquityPoint(at: t0, usd: 2850, wallet: "0xa"),
                       EquityPoint(at: t0.addingTimeInterval(600), usd: 3000, wallet: "0xa", whole: true),
                       EquityPoint(at: t0.addingTimeInterval(900), usd: 50, wallet: "0xb", whole: true)]
        let points = Workspace.portfolioPoints(history, wallet: "0xa", now: 3000, pnl: nil, at: t0.addingTimeInterval(1200)).map { (at: $0.at, usd: $0.usd) }
        #expect(points.map(\.usd) == [3000, 3000])
        let r = PnL.report(.all, now: t0.addingTimeInterval(1200), fills: [], funding: [], unrealized: [:], equity: points, flows: [])
        #expect(r.change == 0 && r.changeSince == t0.addingTimeInterval(600))
        // Not read whole now: no value now, the change runs to the last whole point.
        #expect(Workspace.portfolioPoints(history, wallet: "0xa", now: nil, pnl: nil, at: t0).count == 1)
    }
}

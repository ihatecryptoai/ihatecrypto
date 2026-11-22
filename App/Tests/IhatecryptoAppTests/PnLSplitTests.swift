import Foundation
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
    }
}

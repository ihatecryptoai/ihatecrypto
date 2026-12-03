@testable import IhatecryptoApp
import Foundation
import IhatecryptoCore
import Testing

@Test func limitVenuesFeesSideBySide() {
    let orders = WalletCommand.ladder("limit buy SOL at 120, 115, 110 for 30 USDC")!.compactMap(WalletCommand.parse)
    #expect(Workspace.limitSizes(orders) == [10, 10, 10])
    // Jupiter: 0.1% of 30. 1Click: 0.25% of 30, and 0.00012 SOL a payout at $150.
    let fees = Workspace.limitFees(Workspace.limitSizes(orders), solPrice: 150)
    #expect(fees.jupiter == Decimal(string: "0.03")!)
    #expect(fees.oneClick == Decimal(string: "0.129")!)
    // A sale's size is its coins at its price.
    #expect(Workspace.limitSizes([.limitOrder(sell: true, coin: "SOL", on: "solana", price: 200, amount: Decimal(string: "0.5")!, usdcOn: "solana", days: nil)]) == [100])
    // The canonical the NEAR Intents card carries, and the Jupiter one: each order in its own form.
    #expect(Workspace.joined(orders.compactMap(\.onJupiter)).hasPrefix("Jupiter limit buy SOL at 120 for 10 USDC then Jupiter limit buy SOL at 115"))
}

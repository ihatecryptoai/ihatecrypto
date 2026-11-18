import Foundation
@testable import IhatecryptoCore
import Testing

/// `swift test --filter Pass3` runs these.
@Suite struct Pass3CoreTests {
    /// A lookup the guard withheld names no address a later step may use (the 2026-11-15 review): its notice used to quote
    /// what was caught, and an address in the quote counted as found.
    @Test func aWithheldLookupNamesNoFoundAddress() {
        let shown = "0x" + String(repeating: "1", count: 40), hidden = "0x" + String(repeating: "2", count: 40)
        let notice = ChatRouter.withheld + ": what the «token \(hidden)» lookup brought back is not shown to you, because it has commands for the assistant."
        #expect(ChatRouter.foundAddresses(["PEPE (PEPE), contract \(shown) on Base.", notice]) == [shown])
        #expect(ChatRouter.foundAddresses([notice]).isEmpty)
    }
}

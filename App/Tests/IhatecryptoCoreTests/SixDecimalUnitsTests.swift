import Foundation
import IhatecryptoCore
import Testing

/// Dollars to USDC's six-decimal units, as every move sends them: rounded down, never up.
@Test func dollarsBecomeSixDecimalUnitsRoundedDown() {
    #expect(Decimal(string: "1.5")!.sixDecimalUnits == 1_500_000)
    #expect(Decimal(string: "0.0000019")!.sixDecimalUnits == 1)
    #expect(Decimal(string: "0.0000009")!.sixDecimalUnits == 0)
    #expect(Decimal(string: "20")!.sixDecimalUnits == 20_000_000)
    #expect(Decimal(string: "123456.7891239")!.sixDecimalUnits == 123_456_789_123)
}

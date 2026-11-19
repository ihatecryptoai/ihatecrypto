import Foundation
@testable import IhatecryptoSigner
import SignerAPI
import Testing

/// The signer's limits on settings kept in memory (Signer.testPrefs): the Keychain is never touched.
private func withPrefs(_ values: [String: Any] = [:], _ body: () async throws -> Void) async throws {
    let prefs = SignerPrefs(inMemory: values)
    try await Signer.$testPrefs.withValue(prefs) { try await body() }
}

private let day: TimeInterval = 86_400

@Test func automationStopsAtItsDayAndGivesBackARefund() async throws {
    try await withPrefs { () async throws in
        #expect(try Limits.takeAutomation(60) == nil)
        let over = try #require(try Limits.takeAutomation(50))
        #expect(over.contains("$100 a day") && over.contains("$60 spent today"))
        Limits.refund(.automation, 60)
        #expect(try Limits.takeAutomation(50) == nil)
    }
}

@Test func automationCountsTheWeekAndForgetsWhatIsOlder() async throws {
    let now = Date().timeIntervalSince1970
    // 450 over the last six days, nothing today; and 1,000 eight days ago, which no longer counts.
    let spent: [[Double]] = [[now - 8 * day, 1000]] + (1...5).map { [now - Double($0) * day - 60, 90] }
    try await withPrefs(["spent-automation": spent]) { () async throws in
        #expect(Limits.Budget.automation.spent(within: 7 * day) == 450)
        #expect(try Limits.takeAutomation(50) == nil)
        let over = try #require(try Limits.takeAutomation(10))
        #expect(over.contains("$500 a week"))
    }
}

@Test func theTradingKeyStopsAtAnOrderAndAtItsDay() async throws {
    try await withPrefs { () async throws in
        #expect(Limits.agentOver(1001)?.contains("$1000 an order") == true)
        for _ in 0..<5 { #expect(try Limits.takeAgent(1000) == nil) }
        #expect(try Limits.takeAgent(1)?.contains("$5000 a day") == true)
    }
}

@Test func anAmountThatIsNotANumberIsNeverSigned() async throws {
    try await withPrefs { () async throws in
        #expect(throws: (any Error).self) { try Limits.takeAutomation(.nan) }
        #expect(throws: (any Error).self) { try Limits.takeAgent(.nan) }
        #expect(Limits.Budget.automation.spent(within: day) == 0)
    }
}

@Test func requestsSentTogetherNeverSpendPastTheDay() async throws {
    try await withPrefs { () async throws in
        let passed = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    do { return try Limits.takeAutomation(10) == nil } catch { return false }
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(passed == 10)
        #expect(Limits.Budget.automation.spent(within: day) == 100)
    }
}

@Test func storedLimitsCountOnlyWhenTheyAreLimits() async throws {
    var mine = SignerLimits.standard
    mine.automationDay = 20
    try await withPrefs(["limits": try JSONEncoder().encode(mine)]) { () async throws in
        #expect(Limits.current.automationDay == 20)
        #expect(try Limits.takeAutomation(25)?.contains("$20 a day") == true)
    }
    var broken = SignerLimits.standard
    broken.automationDay = 0
    try await withPrefs(["limits": try JSONEncoder().encode(broken)]) { () async throws in
        #expect(Limits.current == .standard)
    }
}

@Test func onlyTheWalletsAreCarriedFromTheOldPreferencesFile() {
    for key in ["wallets", "activeWallet", "solana", "evm", "near"] { #expect(SignerPrefs.carried(key)) }
    for key in ["limits", "spent-automation", "sessionSeconds", "agent-hyperliquid"] { #expect(!SignerPrefs.carried(key)) }
}

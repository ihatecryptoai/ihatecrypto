import CryptoKit
import Foundation
@testable import JupiterSwap
@testable import Ledger
@testable import SolanaChain
import Testing
import WalletCore

/// What a token transfer signed on the Ledger pays: the payee is one of ours or an approved address only when the
/// destination is exactly its associated account for the mint, under the mint's own program (SPL Token or Token-2022).
@Test func aLedgerTokenTransferNamesItsPayeeOnlyByItsOwnAccount() throws {
    let payer = Base58.encode(try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 7, count: 32)).publicKey.rawRepresentation)
    let payee = Base58.encode(Data(repeating: 9, count: 32)), stranger = Base58.encode(Data(repeating: 11, count: 32))
    let blockhash = Base58.encode(Data(repeating: 1, count: 32))
    func parsed(_ program: String) throws -> SolanaMessage {
        let message = try SPL.transferMessage(payer: payer, to: payee, mint: SolanaMint.usdc, amount: 1_000_000, decimals: 6,
                                              blockhash: blockhash, program: program)
        return try SolanaMessage.parse(transaction: SolanaTransaction.compact(1) + Data(count: 64) + message)
    }
    for program in [SolanaProgram.token, SolanaProgram.token2022] {
        let m = try parsed(program)
        let found = try #require(LedgerSigner.tokenTransfer(m, accounts: m.staticKeys, owners: [stranger, payee]))
        #expect(found.owner == payee && found.mint == SolanaMint.usdc)
        #expect(found.account == (try SPL.associatedAccount(owner: payee, mint: SolanaMint.usdc, program: program)))
        // Not one of the owners named: no payee is vouched for.
        #expect(LedgerSigner.tokenTransfer(m, accounts: m.staticKeys, owners: [stranger]) == nil)
    }
}

/// Jupiter's recurring order as its API lists it: amounts as strings or numbers, the fills counted, the date with or
/// without fractions; an entry without its key or mints is skipped.
@Test func aJupiterDCAOrderIsReadFromTheAPIsListing() throws {
    let listed: [String: Any] = ["orderKey": "Order1", "inputMint": SolanaMint.usdc, "outputMint": SolanaMint.wsol,
                                 "inDeposited": "100", "inUsed": "50.5", "inAmountPerCycle": NSNumber(value: 50), "cycleFrequency": "86400",
                                 "outReceived": "0.25", "createdAt": "2026-11-18T10:00:00.123Z", "trades": [[:], [:]]]
    let o = try #require(JupiterRecurring.order(listed))
    #expect(o.key == "Order1" && o.inputMint == SolanaMint.usdc && o.outputMint == SolanaMint.wsol)
    #expect(o.deposited == 100 && o.used == Decimal(string: "50.5")! && o.perCycle == 50 && o.every == 86_400)
    #expect(o.received == Decimal(string: "0.25")! && o.fills == 2)
    #expect(o.createdAt == (try Date("2026-11-18T10:00:00.123Z", strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))))
    var plain = listed
    plain["createdAt"] = "2026-11-18T10:00:00Z"
    #expect(JupiterRecurring.order(plain)?.createdAt == (try Date("2026-11-18T10:00:00Z", strategy: .iso8601)))
    var keyless = listed
    keyless["orderKey"] = nil
    #expect(JupiterRecurring.order(keyless) == nil)
}

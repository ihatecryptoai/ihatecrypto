import ExecutionCore
import TradeExecution
import Foundation
@testable import IhatecryptoApp
import IhatecryptoCore
import Testing

/// The 2026-11-18 money-loss audit: what the app says about a scheduled buy with no outcome, about «stop recurring
/// buys» while Jupiter still buys, and about a refund it can't take out.
@Suite struct AuditAppTests {
    /// A scheduled buy that was sent and has no outcome is never «failed»: it may have bought, and the notice sent the
    /// user to buy the same again by hand. With nothing out, there is nothing unknown to say.
    @Test func aScheduledBuyWithNoOutcomeIsNotSaidFailed() throws {
        let link = "https://solscan.io/tx/sig"
        for language in ["English", "Russian", "Spanish"] {
            let text = try #require(Workspace.scheduledBuyUnknown("SOL", error: "Transaction status still unknown after 120 s: sig", sent: [link],
                                                                  next: "Nov 25", in: language))
            #expect(text.contains(link) && text.contains("Nov 25") && text.contains("sig."), "\(language)")
            #expect(!text.lowercased().contains("failed") && !text.contains("не прошла") && !text.contains("falló"), "\(language)")
        }
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "x", sent: [link], next: "n", in: "English")?.contains("status unknown") == true)
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "x", sent: [link], next: "n", in: "Russian")?.contains("статус неизвестен") == true)
        // A schedule stopped meanwhile has no next run: said in the notice's own language.
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "x", sent: [link], next: nil, in: "English")?.hasSuffix("No next one: the schedule was stopped.") == true)
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "x", sent: [link], next: nil, in: "Russian")?.hasSuffix("Следующей не будет: расписание остановлено.") == true)
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "x", sent: [link], next: nil, in: "Spanish")?.contains("stopped") == false)
        #expect(Workspace.scheduledBuyUnknown("SOL", error: "The simulation failed, so nothing was signed", sent: [], next: "n", in: "English") == nil)
        // The journal's «signed» NEAR send is where to look for it, by the hash it was signed under.
        #expect(Workspace.whereToLook(.init(chain: "near", id: "9xYz", kind: .signed, note: "send 5 NEAR to Bob"), solana: "") == "https://nearblocks.io/txns/9xYz")
    }

    /// «Stop recurring buys» stops ihatecrypto's own schedules, and says so at once. A Jupiter recurring order keeps
    /// buying on chain: the line after it says so with the words that cancel it, in the words that language's chat
    /// takes, and never «there were none» over one.
    @Test func stoppingSchedulesNamesJupiterOrdersThatStillBuy() {
        #expect(Workspace.schedulesStopped(0, in: "English") == "There were no scheduled purchases of ihatecrypto's own.")
        #expect(Workspace.schedulesStopped(2, in: "English") == "Scheduled purchases stopped (2).")
        #expect(Workspace.jupiterStillBuys(0, in: "English") == nil)
        let cancel = ["English": "«cancel Jupiter DCA»", "Russian": "«отмени Jupiter DCA»", "Spanish": "«cancela Jupiter DCA»"]
        let show = ["English": "«show Jupiter DCA»", "Russian": "«покажи Jupiter DCA»", "Spanish": "«muestra Jupiter DCA»"]
        for language in ["English", "Russian", "Spanish"] {
            let running = Workspace.jupiterStillBuys(1, in: language)
            #expect(running?.contains("Jupiter DCA") == true && running?.contains(cancel[language]!) == true, "\(language)")
            // Jupiter silent: not «none», and the words that list them.
            #expect(Workspace.jupiterStillBuys(nil, in: language)?.contains(show[language]!) == true, "\(language)")
            // Each of those words is one the chat's own parser takes.
            for words in [cancel[language]!, show[language]!] {
                let typed = words.trimmingCharacters(in: CharacterSet(charactersIn: "«»"))
                #expect(WalletCommand.parse(typed) == (words == cancel[language]! ? .jupiterDCACancel(nil) : .jupiterDCAOrders), "\(typed)")
            }
        }
        #expect(Workspace.jupiterStillBuys(1, in: "English")?.contains("keeps buying") == true)
        #expect(Workspace.jupiterStillBuys(1, in: "Russian")?.contains("продолжает покупать") == true)
    }

    /// A close, a stop's move or an entry whose order was signed and has no outcome (its reply lost) is «Sent, status
    /// unknown» with where to look, never «Failed»: the model then offered the same close as a card, and it closed a
    /// share of what was left. With nothing out it is the plain failure it was.
    @Test func aPositionMoveWithNoOutcomeIsNotSaidFailed() {
        let lost = "The partial close's reply didn't come (The network connection was lost.) and the ETH position still reads 0.5"
        let sent = [Workspace.whereToLook(.init(chain: "hyperliquid", id: "1763456789000", kind: .signed, note: "partial close"), solana: "")]
        #expect(sent == ["Hyperliquid «partial close»"])
        let unknown = Workspace.stopped(lost, sent: sent, failed: "Failed: ", in: "English")
        #expect(unknown == "Sent, status unknown: \(lost). Look at «portfolio» before doing it again: Hyperliquid «partial close».")
        #expect(!unknown.contains("Failed"))
        #expect(Workspace.stopped(lost, sent: sent, failed: "Не вышло: ", in: "Russian").hasPrefix("Отправлено, статус неизвестен: "))
        #expect(!Workspace.stopped(lost, sent: sent, failed: "Не вышло: ", in: "Russian").contains("Не вышло"))
        #expect(Workspace.stopped("The signer declined.", sent: [], failed: "Failed: ", in: "English") == "Failed: The signer declined.")
    }

    /// «receive N X from <network>» asks where a refund goes and binds 1Click's refund there (refund32): the sender's own
    /// address on that network, or a saved name, never the NEAR Intents account nothing can withdraw from.
    @Test func aReceiveRefundGoesBackToTheSendersAddress() throws {
        let sui = "0x" + String(repeating: "ab", count: 32)
        #expect(try Workspace.refundAnswer(sui, network: "sui", saved: [])?.get() == sui)
        #expect(try Workspace.refundAnswer("«\(sui)».", network: "sui", saved: [])?.get() == sui)
        let saved = SavedAddress(name: "Bybit SUI", address: sui, network: .sui)
        #expect(try Workspace.refundAnswer("bybit sui", network: "sui", saved: [saved])?.get() == sui)
        // A Bitcoin address to a Sui receive: refused with the reason, asked again.
        if case .failure? = Workspace.refundAnswer("bc1qcr8te4kr609gcawutmrza0j4xv80jy8z306fyu", network: "sui", saved: []) {} else { Issue.record("not refused") }
        // A new request isn't an address: the wait ends and the message is read as itself.
        if case .some = Workspace.refundAnswer("сколько у меня SOL?", network: "sui", saved: []) { Issue.record("a question read as an address") }
        let note = ReceiveAcrossBoard.refundNote(sui)
        #expect(note.hasSuffix("goes back to the address you send from: \(sui)") && !note.contains("NEAR Intents account"))
        #expect(!note.contains(";") && !note.contains("…"))
    }

    /// The plan and the Confirm measure the risk rules against one capital (riskcap): the plan's own number, with
    /// Hyperliquid and Solana's USDC read again. The live run had $39.41 in the plan and $16.05 at Confirm.
    @Test func thePlanAndTheConfirmMeasureOneCapital() {
        // The plan: 10 USDC on Solana, 6.05 on Hyperliquid, and 23.36 in tokens, vaults and EVM USDC.
        let plan: Decimal = 39.41, elsewhere = plan - 10 - Decimal(string: "6.05")!
        #expect(Executor.riskCapital(hyperliquid: Decimal(string: "6.05")!, solanaUSDC: 10, evmUSDC: 3, elsewhere: elsewhere) == plan)
        // Hyperliquid moved by a dollar since: the Confirm sees that dollar, not a different definition.
        #expect(Executor.riskCapital(hyperliquid: Decimal(string: "5.05")!, solanaUSDC: 10, evmUSDC: 3, elsewhere: elsewhere) == plan - 1)
        // Without the plan's number (a caller that has none): only what is read here, the EVM USDC with it.
        #expect(Executor.riskCapital(hyperliquid: 6, solanaUSDC: 10, evmUSDC: 3, elsewhere: nil) == 19)
        // A loan bigger than the rest counts the same as in the plan: both see the same (negative) remainder.
        #expect(Executor.riskCapital(hyperliquid: 6, solanaUSDC: 10, evmUSDC: 3, elsewhere: -50) == -34)
    }
}

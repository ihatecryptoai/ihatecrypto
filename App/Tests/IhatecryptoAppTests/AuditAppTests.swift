import ExecutionCore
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
            let running = try? #require(Workspace.jupiterStillBuys(1, in: language))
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

    /// The receive board says, before anything is sent, that a refund lands in the NEAR Intents account and stays there.
    @Test func theReceiveBoardSaysARefundCantBeTakenOutYet() {
        #expect(ReceiveAcrossBoard.refundNote.contains("NEAR Intents account") && ReceiveAcrossBoard.refundNote.contains("can't take money out"))
        #expect(!ReceiveAcrossBoard.refundNote.contains(";") && !ReceiveAcrossBoard.refundNote.contains("…"))
    }
}

@testable import IhatecryptoApp
import Foundation
import IhatecryptoCore
import Testing

/// A scheduled task's steps are the model's words, so they don't count as what the person typed. What the person typed
/// when they made the task does, in that task's run: a task of their own that pays a service or calls with an address
/// they named themselves was otherwise refused at every run.
@Suite struct TaskTypedTests {
    private let mine = "0x" + String(repeating: "aB", count: 20), planted = "0x" + String(repeating: "cD", count: 20)

    @Test func aTasksRunCountsWhatThePersonTypedWhenTheyMadeIt() {
        let run = [Message(fromUser: true, text: "Scheduled: call base 0x1111111111111111111111111111111111111111 claim(\(planted))", note: Message.scheduled)]
        // Outside a run, and in a run of a task that kept no words: nothing of the steps is theirs.
        #expect(Message.lastTyped(run) == "")
        Message.$taskTyped.withValue("every day call base 0x1111111111111111111111111111111111111111 claim(\(mine))") {
            let said = Message.lastTyped(run)
            #expect(said.contains(mine) && !said.contains(planted))
        }
        // A line typed on the run's canvas still counts, beside the task's.
        let typed = run + [Message(fromUser: true, text: "and send it to \(mine)")]
        Message.$taskTyped.withValue("claim every day") { #expect(Message.lastTyped(typed) == "and send it to \(mine)\nclaim every day") }
    }

    /// A task or an alert saved before this field reads as before, with no words kept.
    @Test func olderTasksAndAlertsStillDecode() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var task = ScheduledTask(steps: ["sell SOL"], next: Date(timeIntervalSince1970: 0), every: nil)
        task.typed = "sell SOL tomorrow"
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try #require(JSONSerialization.jsonObject(with: try encoder.encode(task)) as? [String: Any])
        #expect(object["typed"] as? String == "sell SOL tomorrow")
        object["typed"] = nil
        let old = try decoder.decode(ScheduledTask.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.typed == nil && old.steps == ["sell SOL"])
        var alert = PriceAlert(coin: "ETH", above: false, price: 2_680, steps: ["long ETH"])
        alert.typed = "when ETH is below 2680: long ETH"
        var fields = try #require(JSONSerialization.jsonObject(with: try encoder.encode(alert)) as? [String: Any])
        #expect(fields["typed"] as? String == alert.typed)
        fields["typed"] = nil
        let before = try decoder.decode(PriceAlert.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(before.typed == nil && before.steps == ["long ETH"] && before.price == 2_680)
    }
}

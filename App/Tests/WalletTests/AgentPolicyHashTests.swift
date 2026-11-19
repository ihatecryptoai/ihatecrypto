import AgentAPIKit
import CryptoKit
import Foundation
import Testing

/// The agent wallet signs only rules whose hash is the one the Agent API names (AgentWallet.swift): sha256 of the policy
/// as JSON with sorted keys, no spaces and unescaped slashes, however the policy came written.
@Test func aPolicyHashIgnoresKeyOrderAndSpacesButNotItsRules() throws {
    let canonical = #"{"budget":{"daily_usd":20},"frozen":false,"memo":"a/b"}"#
    let expected = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    let written = #"{ "memo" : "a\/b", "frozen": false, "budget": { "daily_usd": 20 } }"#
    #expect(AgentAPI.policyHash(Data(written.utf8)) == expected)
    #expect(AgentAPI.policyHash(Data(canonical.utf8)) == expected)
    let more = #"{"budget":{"daily_usd":200},"frozen":false,"memo":"a/b"}"#
    #expect(AgentAPI.policyHash(Data(more.utf8)) != expected)
    #expect(AgentAPI.policyHash(Data("not json".utf8)) == nil)
}

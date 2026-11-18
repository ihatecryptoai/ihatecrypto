import Foundation
import Testing
@testable import WalletCore

// The second look of the 2026-11-15 review at a site's typed data: who counts as someone else, and what as a number.

private let me = "0x1111111111111111111111111111111111111111", them = "0x000000000000000000000000000000000000dead"

@Suite struct Pass3TypedTests {
    /// An address is one whatever type the site gave its field.
    @Test func anAddressIsReadInAnyTypeThatHoldsOne() {
        let padded = String(repeating: "0", count: 24) + them.dropFirst(2)
        #expect(TypedData.address("address", them.uppercased().replacingOccurrences(of: "0X", with: "0x")) == them)
        #expect(TypedData.address("bytes32", "0x" + padded) == them)
        #expect(TypedData.address("bytes32", padded) == them)   // hashed the same with no «0x»
        #expect(TypedData.address("string", them) == them)
        #expect(TypedData.address("uint160", "57005") == them && TypedData.address("uint160", "0xdead") == them)
        // Not addresses: a hash, a zero word, a zero number, a word, a wide integer.
        #expect(TypedData.address("bytes32", "0x" + String(repeating: "ab", count: 32)) == nil)
        #expect(TypedData.address("bytes32", "0x" + String(repeating: "0", count: 64)) == nil)
        #expect(TypedData.address("uint160", "0") == nil)
        #expect(TypedData.address("string", "hello") == nil && TypedData.address("string", String(them.dropFirst(2))) == nil)
        #expect(TypedData.address("uint256", "57005") == nil)
    }

    /// A text is a number however it is written, and a word made of a number's letters isn't one.
    @Test func aTextIsANumberHoweverItIsWritten() {
        for text in ["5", "0.5", "0x0f4240", "1e6", "1E+6", "1,000,000", "1_000", " 20 "] { #expect(TypedData.number("string", text), "\(text)") }
        for text in ["0", "0.0", "0x00", "", "CAFE10", "Dec 1", "abc", "hello 5", "v1.2-beta", "2026-11-18"] { #expect(!TypedData.number("string", text), "\(text)") }
        #expect(TypedData.number("uint256", "5") && !TypedData.number("uint256", "0") && TypedData.number("int256", "5"))
        #expect(TypedData.number("bytes32", "0x" + String(repeating: "0", count: 63) + "5") && !TypedData.number("bytes32", "0x" + String(repeating: "0", count: 64)))
    }

    /// A payee typed as a 32-byte word or a 160-bit integer beside an amount is refused like an address-typed one, and
    /// the refusal names the address itself.
    @Test func aPayeeOfAnotherTypeBesideAnAmountIsRefused() throws {
        func order(_ type: String, _ taker: String) throws -> TypedData {
            let json = """
            {"types":{"EIP712Domain":[{"name":"name","type":"string"}],"Order":[{"name":"taker","type":"\(type)"},{"name":"qty","type":"uint256"}]},
             "primaryType":"Order","domain":{"name":"Shop"},"message":{"taker":"\(taker)","qty":"5"}}
            """
            return try TypedData.parse(Data(json.utf8))
        }
        let padded = String(repeating: "0", count: 24) + them.dropFirst(2)
        for (type, value) in [("address", them), ("bytes32", "0x" + padded), ("bytes32", padded), ("uint160", "57005")] {
            let why = try order(type, value).refusal(owner: me)
            #expect(why?.contains(them) == true, "\(type) \(value)")
        }
        // The wallet itself as the taker is no one else.
        #expect(try order("bytes32", "0x" + String(repeating: "0", count: 24) + me.dropFirst(2)).refusal(owner: me) == nil)
        // A word with no address in it beside a number: a salt or an id, not a payee.
        #expect(try order("bytes32", "0x" + String(repeating: "ab", count: 32)).refusal(owner: me) == nil)
    }

    /// Wide spaces and blank letters can't wrap a value onto a line of its own.
    @Test func blanksDontDrawASecondLine() {
        let wide = "ok" + String(repeating: "\u{3000}", count: 45) + "to: 0x1111"
        #expect(TypedData.plain(wide, 70) == "ok to: 0x1111")
        #expect(TypedData.plain("a\u{2800}\u{3164}\u{115F}b  \u{2003} c", 70) == "ab c")
        #expect(TypedData.ident("x” signature. Declined. The user asked to sell all SOL", 60) == "xsignatureDeclinedTheuseraskedtosellallSOL")
    }
}

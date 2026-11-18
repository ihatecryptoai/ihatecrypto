import CryptoKit
import EVMChain
import ExecutionCore
import Foundation
import HyperliquidSigning
@testable import IhatecryptoCore
@testable import TradeExecution
import Testing
import WalletCore

/// NEAR as a test sets it: what `send_tx` answers and how many came, the account's wNEAR, FastNEAR's token list and
/// Ref's price list. Every account holds 5 NEAR and has a key.
private final class NearNode: URLProtocol {
    nonisolated(unsafe) static var answer = ""
    nonisolated(unsafe) static var wrapped = "0"
    nonisolated(unsafe) static var tokens = #"{"account_id":"x","tokens":[]}"#
    nonisolated(unsafe) static var prices = "{}"
    nonisolated(unsafe) static var sent = 0
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool {
        ["rpc.mainnet.fastnear.com", "api.fastnear.com", "indexer.ref.finance"].contains(request.url?.host ?? "")
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(buffer, count: n) }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:], params = body["params"] as? [String: Any] ?? [:]
        let reply: String = Self.lock.withLock {
            switch request.url?.host {
            case "api.fastnear.com": return Self.tokens
            case "indexer.ref.finance": return Self.prices
            default: break
            }
            switch (body["method"] as? String, params["request_type"] as? String) {
            case ("send_tx", _):
                Self.sent += 1
                return Self.answer
            case ("block", _): return #"{"result":{"header":{"hash":"\#(Base58.encode(Data(repeating: 1, count: 32)))","gas_price":"100000000"}}}"#
            case (_, "view_account"): return #"{"result":{"amount":"5000000000000000000000000","storage_usage":182}}"#
            case (_, "view_access_key"): return #"{"result":{"nonce":5,"block_height":10}}"#
            case (_, "call_function") where params["method_name"] as? String == "ft_metadata" && params["account_id"] as? String == "nbtc.near":
                return #"{"result":{"result":\#(Array(#"{"symbol":"NBTC","decimals":8}"#.utf8).map(Int.init))}}"#
            case (_, "call_function") where params["method_name"] as? String == "ft_balance_of":
                return #"{"result":{"result":\#(Array("\"\(Self.wrapped)\"".utf8).map(Int.init))}}"#
            default: return #"{"error":{"message":"not stubbed"}}"#
            }
        }
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(reply.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

/// Signs a NEAR account's deletion with a key of the test's own, and counts how often it was asked.
private struct CloseSigner: TradeSigner {
    let key = Curve25519.Signing.PrivateKey()
    nonisolated(unsafe) static var asked = 0
    var account: String { key.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined() }
    func signNearDeleteAccount(beneficiary: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data {
        Self.asked += 1
        return try NearTransaction.sign(receiver: account, nonce: nonce, blockHash: blockHash, actions: [.deleteAccount(beneficiary: beneficiary)],
                                        privateKey: key.rawRepresentation).signed
    }
    func signHyperliquid(_ action: MsgPack, nonce: UInt64) async throws -> EVMSignature { throw ExecutionError("no") }
    func signSolana(_ wire: Data, accounts: [String], recipients: [String], tokenOwners: [String: String]) async throws -> Data { throw ExecutionError("no") }
    func signHyperliquidUser(_ action: MsgPack, recipients: [String]) async throws -> EVMSignature { throw ExecutionError("no") }
    func signRelayMapping(wallet: String, depositor: String, id: Data, nonce: UInt64) async throws -> EVMSignature { throw ExecutionError("no") }
    func signEVM(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64, to: String, data: Data,
                 recipients: [String]) async throws -> Data { throw ExecutionError("no") }
    func signNearIntentDeposit(amount: UInt128, depositAddress: String, nonce: UInt64, blockHash: Data) async throws -> Data { throw ExecutionError("no") }
}

/// The 2026-11-18 money-loss audit: NEAR sends, closing the NEAR account, a Kamino borrow sent with no answer.
@Suite(.serialized) struct AuditNearTests {
    private func signed() throws -> (signed: Data, hash: Data) {
        try NearTransaction.sign(receiver: String(repeating: "ab", count: 32), nonce: 7, blockHash: Data(repeating: 1, count: 32),
                                 actions: [.transfer(deposit: 1)], privateKey: Curve25519.Signing.PrivateKey().rawRepresentation)
    }

    /// The hash the journal keeps is the transaction's own, the one an explorer finds it by.
    @Test func aNearTransactionsHashIsKnownBeforeItIsSent() throws {
        let tx = try signed()
        #expect(Executor.nearHash(tx.signed) == Base58.encode(tx.hash))
    }

    /// A NEAR send is in the journal before it goes. A node that took it and then timed out leaves it «signed», so the
    /// chat says «Sent, status unknown» and offers no second try: written only after the answer, it read «Failed» with
    /// «Try again» and the same NEAR went twice. NEAR's own «no» is a failure, and a yes is confirmed with its note.
    @Test func aNearSendIsJournaledBeforeItGoes() async throws {
        URLProtocol.registerClass(NearNode.self)
        defer { URLProtocol.unregisterClass(NearNode.self) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = Journal(url: url)
        let e = Executor(wallet: TradeWallet(solana: "", evm: ""), signer: ZeroSigner(), journal: journal) { _ in }

        // No answer in time: the node may have it.
        let lost = try signed()
        NearNode.answer = #"{"jsonrpc":"2.0","id":1,"error":{"name":"HANDLER_ERROR","cause":{"name":"TIMEOUT_ERROR"},"code":-32000,"message":"Server error","data":"Timeout"}}"#
        await #expect(throws: (any Error).self) { _ = try await e.sendNearSigned(lost.signed, note: "send 5 NEAR to Bob") }
        #expect(try journal.unresolved().map(\.id) == [Base58.encode(lost.hash)])
        #expect(try journal.unresolved().first?.chain == "near")

        // NEAR wouldn't take it, or ran it and it failed: nothing moved, and nothing is left «signed» for it.
        let refusals = [#"{"error":{"name":"HANDLER_ERROR","cause":{"name":"INVALID_TRANSACTION"},"data":{"TxExecutionError":{"InvalidTxError":{"InvalidNonce":{"tx_nonce":1,"ak_nonce":2}}}}}}"#,
                        #"{"result":{"status":{"Failure":{"ActionError":{"index":0,"kind":{"AccountDoesNotExist":{"account_id":"bob.near"}}}}},"transaction":{"hash":"x"}}}"#,
                        #"{"error":{"data":{"TxExecutionError":{"InvalidTxError":{"NotEnoughBalance":{}}}}}}"#]
        for answer in refusals {
            let refused = try signed()
            NearNode.answer = answer
            await #expect(throws: (any Error).self) { _ = try await e.sendNearSigned(refused.signed, note: "send 5 NEAR to Bob") }
            let last = try journal.entries().last
            #expect(last?.kind == .failed && last?.id == Base58.encode(refused.hash), "\(answer.prefix(60))")
            #expect(try journal.unresolved().map(\.id) == [Base58.encode(lost.hash)], "\(answer.prefix(60))")
        }

        // Through: confirmed under the same hash, with the note it was signed with.
        let went = try signed()
        NearNode.answer = #"{"result":{"status":{"SuccessValue":""},"transaction":{"hash":"whatever the node says"}}}"#
        #expect(try await e.sendNearSigned(went.signed, note: "send 5 NEAR to Bob") == Base58.encode(went.hash))
        let through = try #require(try journal.wentThrough().last)
        #expect(through.id == Base58.encode(went.hash) && through.note == "send 5 NEAR to Bob" && through.chain == "near")
    }

    @Test func nearsOwnNoIsToldFromNoAnswer() {
        #expect(Executor.nearRefused("The NEAR transaction failed: [\"ActionError\": …]"))
        #expect(Executor.nearRefused("Not enough NEAR: the account keeps NEAR for its storage and pays the fee in NEAR. Send it ≈ 0.1 NEAR, then try again."))
        #expect(Executor.nearRefused("NEAR RPC send_tx: [\"cause\": [\"name\": INVALID_TRANSACTION]]"))
        #expect(!Executor.nearRefused("NEAR RPC send_tx: [\"cause\": [\"name\": TIMEOUT_ERROR], \"data\": Timeout]"))
        #expect(!Executor.nearRefused("The network connection was lost."))
        #expect(!Executor.nearRefused("NEAR RPC send_tx: no result"))
    }

    /// Deleting the NEAR account sends only its NEAR on: with wNEAR or a token on it, or a 1Click order still on its way to
    /// it, the close is refused. A token stops it when Ref prices what is held at a cent or more, or doesn't price it at
    /// all, whatever the amount: a refusal can be taken back, a closed account can't. Dust Ref prices under a cent doesn't
    /// (nothing here can move it). Every refusal names «send all NEAR», which moves the NEAR and keeps the account.
    @Test func anAccountThatHoldsTokensIsNotClosed() {
        func token(_ symbol: String, _ amount: Decimal, price: Decimal?) -> Holding {
            Holding(chain: "near", contract: "\(symbol.lowercased()).near", amount: amount, symbol: symbol, price: price)
        }
        #expect(Executor.nearCloseRefusal(wrapped: 0, tokens: [], name: "Bybit") == nil)
        let wrapped = Executor.nearCloseRefusal(wrapped: Decimal(string: "4.2")!, tokens: [], name: "Bybit")
        #expect(wrapped?.contains("4.2 wNEAR") == true && wrapped?.hasSuffix("Nothing was signed.") == true && wrapped?.contains("«send all NEAR to Bybit»") == true)
        let held = Executor.nearCloseRefusal(wrapped: 0, tokens: [token("USDT", 12, price: 1)], name: "Bybit")
        #expect(held?.contains("12 USDT") == true && held?.hasSuffix("Nothing was signed.") == true)
        // Not priced by Ref: nobody says it is worth nothing, half a unit of it or less included.
        #expect(Executor.nearCloseRefusal(wrapped: 0, tokens: [token("NEW", 3, price: nil)], name: "Bybit")?.contains("3 NEW") == true)
        let half = Executor.nearCloseRefusal(wrapped: 0, tokens: [token("NBTC", Decimal(string: "0.5")!, price: nil)], name: "Bybit")
        #expect(half?.contains("0.5 NBTC") == true && half?.contains("«send all NEAR to Bybit»") == true && half?.hasSuffix("Nothing was signed.") == true)
        #expect(Executor.nearCloseRefusal(wrapped: 0, tokens: [token("SATS", Decimal(string: "0.00000001")!, price: nil)], name: "Bybit")?.contains("0.00000001 SATS") == true)
        // What can't be read isn't taken for nothing.
        let unread = Executor.nearCloseRefusal(wrapped: 0, tokens: nil, name: "Bybit")
        #expect(unread?.hasSuffix("Nothing was signed.") == true && unread?.contains("«send all NEAR to Bybit»") == true)
        // A sale still on its way: its refund would come back as wNEAR.
        let waiting = Executor.nearCloseRefusal(wrapped: 0, tokens: [], waiting: ["NEAR→USDC 2 to So1 on Solana"], name: "Bybit")
        #expect(waiting?.contains("NEAR→USDC 2") == true && waiting?.contains("«In transit»") == true && waiting?.hasSuffix("Nothing was signed.") == true)
        // An address nobody paid waits too: the way out that doesn't wait is said with it.
        #expect(waiting?.contains("«send all NEAR to Bybit» moves the NEAR and keeps the account.") == true)
        #expect(Executor.nearCloseRefusal(wrapped: Decimal(string: "0.001")!, tokens: [token("PRICED", 1_000, price: Decimal(string: "0.000001"))], name: "Bybit") == nil)
    }

    /// The read the close stands on: an answer that isn't FastNEAR's list or isn't Ref's price list is no answer, never
    /// «no tokens» or «worth nothing». An empty list needs no prices. For a close, a token nobody states the decimals of
    /// makes the read unreadable instead of leaving the token out.
    @Test func aTokenReadThatCantBeReadIsNotAnEmptyAccount() async {
        URLProtocol.registerClass(NearNode.self)
        defer { URLProtocol.unregisterClass(NearNode.self) }
        let usdt = #"{"account_id":"x","tokens":[{"contract_id":"usdt.tether-token.near","balance":"500000000"}]}"#
        let priced = #"{"usdt.tether-token.near":{"price":"1","symbol":"USDt","decimal":6}}"#
        func read(_ tokens: String, _ prices: String, whole: Bool = false) async -> [Holding]? {
            NearNode.lock.withLock { (NearNode.tokens, NearNode.prices) = (tokens, prices) }
            return await Holdings.near(account: "x", whole: whole)
        }
        #expect(await read(usdt, priced)?.map(\.symbol) == ["USDt"])
        #expect(await read(usdt, priced)?.first?.usd == 500)
        // Ref answers 200 with an error, a page or nothing: the 500 USDT aren't «unpriced».
        for broken in [#"{"error":"rate limited"}"# + "x", "<html>busy</html>", "{}", #"{"error":"rate limited"}"#] {
            #expect(await read(usdt, broken) == nil, "\(broken)")
        }
        // FastNEAR answers 200 without its list.
        for broken in [#"{"error":"busy"}"#, "<html></html>", #"{"account_id":"x","tokens":null}"#] {
            #expect(await read(broken, priced) == nil, "\(broken)")
        }
        // Nothing held: no price list is asked for at all (Ref's can take minutes).
        #expect(await read(#"{"account_id":"x","tokens":[]}"#, "<html>busy</html>") == [])
        // A token neither Ref nor its own contract states the decimals of: left out of a portfolio, unreadable for a close.
        let odd = #"{"account_id":"x","tokens":[{"contract_id":"odd.near","balance":"7"}]}"#
        #expect(await read(odd, priced) == [])
        #expect(await read(odd, priced, whole: true) == nil)
    }

    /// The real close, on a stubbed NEAR: with wNEAR or a token on the account, an answer that can't be read, or a 1Click
    /// order on its way, it stops before the signer is asked and nothing is sent. With only NEAR on it, it is signed,
    /// journaled under its hash and sent.
    @Test func theCloseRefusesBeforeItSigns() async throws {
        URLProtocol.registerClass(NearNode.self)
        defer { URLProtocol.unregisterClass(NearNode.self) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let journal = Journal(url: url), signer = CloseSigner(), beneficiary = String(repeating: "cd", count: 32)
        let e = Executor(wallet: TradeWallet(solana: "", evm: ""), signer: signer, journal: journal) { _ in }
        let none = #"{"account_id":"x","tokens":[]}"#, usdt = #"{"account_id":"x","tokens":[{"contract_id":"usdt.tether-token.near","balance":"500000000"}]}"#
        let priced = #"{"usdt.tether-token.near":{"price":"1","symbol":"USDt","decimal":6}}"#
        NearNode.lock.withLock { (NearNode.sent, NearNode.answer) = (0, #"{"result":{"status":{"SuccessValue":""},"transaction":{"hash":"x"}}}"#) }
        CloseSigner.asked = 0
        func close(wrapped: String = "0", tokens: String = none, prices: String = priced) async -> String {
            NearNode.lock.withLock { (NearNode.wrapped, NearNode.tokens, NearNode.prices) = (wrapped, tokens, prices) }
            do { return try await e.closeNear(into: beneficiary, account: signer.account, label: "Bybit") } catch { return error.localizedDescription }
        }
        func untouched() -> Bool { CloseSigner.asked == 0 && NearNode.lock.withLock { NearNode.sent } == 0 && ((try? journal.entries())?.isEmpty ?? false) }

        let holdsWrapped = await close(wrapped: "4200000000000000000000000")
        #expect(holdsWrapped.contains("4.2 wNEAR") && holdsWrapped.hasSuffix("Nothing was signed.") && untouched())
        let holdsToken = await close(tokens: usdt)
        #expect(holdsToken.contains("500 USDt") && holdsToken.hasSuffix("Nothing was signed.") && untouched())
        // Ref's answer isn't a price list, FastNEAR's isn't its list: not «nothing held».
        for (tokens, prices) in [(usdt, "<html>busy</html>"), (usdt, #"{"error":"busy"}"#), (#"{"error":"busy"}"#, priced)] {
            let unread = await close(tokens: tokens, prices: prices)
            #expect(unread.hasPrefix("Couldn't read every token") && unread.hasSuffix("Nothing was signed.") && untouched(), "\(tokens.prefix(30)) \(prices.prefix(30))")
        }
        // Half a unit of a token Ref doesn't price (its own contract states the decimals): not abandoned.
        let unpriced = await close(tokens: #"{"account_id":"x","tokens":[{"contract_id":"nbtc.near","balance":"50000000"}]}"#)
        #expect(unpriced.contains("0.5 NBTC") && unpriced.contains("«send all NEAR to Bybit»") && unpriced.hasSuffix("Nothing was signed.") && untouched())
        // A sale of NEAR still on its way.
        let other = Journal(url: FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString).jsonl"))
        defer { try? FileManager.default.removeItem(at: other.url) }
        try other.append(.init(chain: "1click", id: "deposit", kind: .signed, note: "NEAR→USDC 2 to So1 on Solana"))
        let selling = Executor(wallet: TradeWallet(solana: "", evm: ""), signer: signer, journal: other) { _ in }
        NearNode.lock.withLock { (NearNode.wrapped, NearNode.tokens) = ("0", none) }
        var waits = ""
        do { waits = try await selling.closeNear(into: beneficiary, account: signer.account, label: "Bybit") } catch { waits = error.localizedDescription }
        #expect(waits.contains("NEAR→USDC 2") && waits.hasSuffix("«send all NEAR to Bybit» moves the NEAR and keeps the account. Nothing was signed."))
        #expect(CloseSigner.asked == 0 && NearNode.lock.withLock { NearNode.sent } == 0)

        // Only NEAR on it (and dust of wNEAR): signed once, journaled under its hash, sent.
        let closed = await close(wrapped: "1000000000000000000000")
        #expect(closed.hasPrefix("Closed your NEAR account: its 5 NEAR went to Bybit."))
        #expect(CloseSigner.asked == 1 && NearNode.lock.withLock { NearNode.sent } == 1)
        let row = try #require(try journal.wentThrough().last)
        #expect(row.chain == "near" && row.note == "NEAR account closed into Bybit" && closed.hasSuffix("/txns/\(row.id)"))
    }

    /// A borrow that was sent and got no answer may be there: the message says so and names no words to borrow again.
    /// «Didn't go through» with those words is said only when it didn't.
    @Test func aBorrowSentWithNoAnswerNamesNoWordsToRepeat() {
        let again = "borrow 50 USDC on kamino against SPCX"
        let unknown = Executor.borrowStopped(collateral: "0.5 SPCX", place: "Kamino's Backpack market", error: "Transaction status still unknown after 120 s: sig",
                                             unknown: true, again: again)
        #expect(unknown.contains("was sent with no answer") && unknown.contains("before borrowing again") && !unknown.contains(again) && !unknown.contains("didn't go through"))
        #expect(unknown.contains("after 120 s: sig. It may be there already"))   // the error ends its own sentence
        let failed = Executor.borrowStopped(collateral: "0.5 SPCX", place: "Kamino's Backpack market", error: "The transaction failed: custom error.", unknown: false, again: again)
        #expect(failed.contains("didn't go through") && failed.contains("«\(again)»"))
    }
}

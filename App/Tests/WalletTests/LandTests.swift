import EVMChain
import ExecutionCore
import Foundation
import Testing
@testable import TradeExecution
import WalletCore

/// A node that has every transaction's receipt at once: status 0x0 for the hashes in `failing`, else 0x1.
nonisolated final class ReceiptNode: URLProtocol {
    nonisolated(unsafe) static var failing: Set<String> = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "land.stub" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(buffer, count: n) }
            stream.close()
        }
        let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let hash = (j["params"] as? [Any])?.first as? String ?? ""
        let reply = #"{"jsonrpc":"2.0","id":1,"result":{"status":"\#(Self.failing.contains(hash) ? "0x0" : "0x1")"}}"#
        client!.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client!.urlProtocol(self, didLoad: Data(reply.utf8))
        client!.urlProtocolDidFinishLoading(self)
    }
}

/// An EVM move is written down before it's sent, and its receipt decides confirmed or failed (Executor.land).
@Test func aLandedMoveIsWrittenDownBeforeItIsSentAndItsReceiptDecides() async throws {
    URLProtocol.registerClass(ReceiptNode.self)
    defer { URLProtocol.unregisterClass(ReceiptNode.self) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("land-journal-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.removeItem(at: url) }
    let journal = Journal(url: url)
    let e = Executor(wallet: TradeWallet(solana: "", evm: ""), signer: ForkSigner(key: Data(count: 32), address: "", batches: false), journal: journal) { _ in }
    let rpc = EVMRPC(url: URL(string: "https://land.stub")!, chainId: 8453), net = EVMNetwork.base

    let good = Data([1, 2, 3]), goodHash = "0x" + Keccak.hash256(good).hex
    var sentAfter: [Journal.Entry.Kind] = []
    let hash = try await e.land(good, on: net, rpc: rpc, note: "Send 1 USDC") { sentAfter = try journal.entries().map(\.kind) }
    #expect(hash == goodHash)
    #expect(sentAfter == [.signed])   // written down before the send, never after it
    #expect(try journal.entries().map(\.kind) == [.signed, .confirmed])

    let bad = Data([4, 5, 6]), badHash = "0x" + Keccak.hash256(bad).hex
    ReceiptNode.failing = [badHash]
    await #expect {
        _ = try await e.land(bad, on: net, rpc: rpc, note: "Send 2 USDC", failure: "The transfer to Relay") {}
    } throws: { "\($0)".contains("The transfer to Relay failed on Base") }
    #expect(try journal.entries().filter { $0.id == badHash }.map(\.kind) == [.signed, .failed])
}

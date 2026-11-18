import EVMChain
import GuardJev
import IhatecryptoCore
import SignerAPI
import SolanaChain
import SwiftUI
import TradeExecution
import TxGuard
import WalletCore
import WebKit

/// One request from a page, waiting for the user in the approval sheet.
struct SiteRequest: Identifiable {
    enum Kind { case connect, connectEVM, message(String), typedData(TypedData), transaction(TxReview, send: Bool), evmTransaction(EVMReview) }
    let id = UUID()
    let origin: String
    let site: SiteCheck.Verdict
    let kind: Kind
    let answer: CheckedContinuation<Bool, Never>
}

/// What a page's transaction would do, worked out before anything is signed.
struct TxReview {
    let wire: Data
    let accounts: [String]
    let tokenOwners: [String: String]
    /// Programs outside the built-in list: signed only if the user allows them here.
    let unknownPrograms: [String]
    let programNames: [String]
    /// The simulated change of each balance for the card: the token, its mint, the signed amount.
    var deltas: [(symbol: String, mint: String, amount: Decimal)] = []
    /// Rows of `deltas` whose token account the transaction closes: all of it leaves, with the account.
    var closed: Set<Int> = []
    /// SOL those accounts held as rent, which may come back to the wallet: shown as rent, not as a gain.
    var rentBack: Decimal = 0
    /// The most it can cost in SOL: Solana's fee for its signatures and its own Compute Budget, and the rent of the token
    /// accounts it opens for the wallet. One signature's fee until the review counts it.
    var feeAndRent = Decimal(SiteCheck.solanaFee(signatures: 1, budget: [])) / 1_000_000_000
    /// Every program it calls, by name, and whether it is on the list ihatecrypto signs for without asking.
    var programs: [(name: String, known: Bool)] = []
    let checks: [String]
    /// Any entry: the transaction is refused, whatever the user clicks.
    let problems: [String]
    /// Jev's second opinion on the site and the transaction; it can only ask for an extra confirmation.
    var jev: JevReview?
    var jevNote: String?

    /// The wallet's own SOL row's key: not wrapped SOL's mint, so a wSOL account's row is never taken for it.
    static let nativeSOL = "native SOL"

    /// The same changes in words, for Jev: «JUP: −1,250 (account closes)».
    var changes: [String] {
        deltas.indices.map { i in
            let d = deltas[i]
            return "\(d.symbol): \((d.amount > 0 ? "+" : d.amount < 0 ? "−" : "") + Fmt.num(abs(d.amount), maxFraction: 9))"
                + (closed.contains(i) ? " (account closes)" : "")
        }
    }

    /// The wallet's SOL beside a real move that only pays the fee and new accounts' rent, or is the rent of an account it
    /// closes coming back: shown with that note, never as a send or a gain. SOL leaving is that only within `feeAndRent`:
    /// anything under 0.05 SOL was, so a site could take that much beside the headline (the 2026-11-13 review).
    func feeLike(_ d: (symbol: String, mint: String, amount: Decimal)) -> Bool {
        d.mint == Self.nativeSOL && deltas.count > 1
            && (d.amount < 0 ? -d.amount <= min(feeAndRent, Decimal(string: "0.05")!) : d.amount > 0 && d.amount <= rentBack)
    }

    /// «You send 5 USDC to Kamino Vault»: what leaves, what arrives, and the program it's for — fee-sized SOL left out.
    var summary: String? {
        let moved = deltas.filter { !feeLike($0) }
        let out = moved.filter { $0.amount < 0 }.map { "\(Fmt.num(-$0.amount, maxFraction: 6)) \($0.symbol)" }
        let into = moved.filter { $0.amount > 0 }.map { "\(Fmt.num($0.amount, maxFraction: 6)) \($0.symbol)" }
        let infra: Set<String> = ["System", "Compute Budget", "SPL Token", "Associated Token", "Address Lookup Table"]
        // Programs of one protocol («Kamino Vault», «Kamino Farms») are that protocol: the money goes to Kamino.
        let work = programs.map(\.name).filter { !infra.contains($0) && !$0.contains("…") }
        let brands = Set(work.map { String($0.split(separator: " ").first ?? Substring($0)) })
        let target = work.count > 1 && brands.count == 1 ? brands.first : work.first
        let to = target.map { " to \($0)" } ?? ""
        switch (out.isEmpty, into.isEmpty) {
        case (false, true): return "You send \(list(out))\(to)"
        case (false, false): return "You send \(list(out)) and get \(list(into))"
        case (true, false): return "You get \(list(into))"
        case (true, true): return deltas.isEmpty ? nil : "Only the network fee"
        }
    }
}

private func list(_ items: [String]) -> String { items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last! }

/// An EVM transaction from a site, decoded and simulated before anything is signed.
struct EVMReview {
    let chain: UInt64
    let to: String
    let value: UInt64
    let data: Data
    /// What it does, in words: «Allow 0xabc… to spend up to 5 USDC».
    let lines: [String]
    /// Simulated change of each of our balances: «USDC (0xaf88…5831): +5».
    let changes: [String]
    /// Foreign addresses money, or the right to spend it, goes to (EVMCall.payees), which the user must confirm.
    let recipients: [String]
    let gas: UInt64
    let problems: [String]
    var jev: JevReview?
    /// The simulation the window shows (nil: none), and how each of its assets reads: «USDC (0x8335…2913)». What's signed
    /// is simulated again after Sign and held to it.
    var simulation: EVMSimulation?
    var names: [String: String] = [:]
    /// The «Network fee up to» the window shows, in wei (nil: no such line). The fee read again after Sign is held to it.
    var fee: Decimal?
}

@Observable
final class Browser {
    let webView: WKWebView
    private let bridge = Bridge()
    var address = "https://jup.ag"
    var title = ""
    var pending: SiteRequest?
    var host = ""
    /// The last page that failed to load, shown under the address bar.
    var loadError: String?
    /// A host on MetaMask's phishing list that the browser refused to open (Phishing.swift).
    var blocked: String?
    /// Origins the user connected in this session.
    private var connected: Set<String> = []
    private var connectedEVM: Set<String> = []
    /// EVM chain a site switched to (Arbitrum by default). Only reading goes to that chain's public RPC.
    private var evmChain: [String: UInt64] = [:]
    static let evmRPC: [UInt64: String] = [1: "https://ethereum-rpc.publicnode.com", 42161: "https://arb1.arbitrum.io/rpc", 8453: "https://mainnet.base.org"]
    /// The nodes that run a site's eth_simulateV1, with spares, since no simulation means no signature (research E-4):
    /// Ethereum's and Base's shared ones (EVMRPC), and for Arbitrum publicnode, since arb1 crashes on it (publicnode
    /// refuses receipts without a token, 2026-09-29), with drpc behind it. Each answered it on 2026-11-05.
    static let evmSimulationRPC: [UInt64: EVMRPC] = [
        1: .ethereum, 8453: .base,
        42161: EVMRPC(url: URL(string: "https://arbitrum-one-rpc.publicnode.com")!, chainId: 42161, fallbacks: [URL(string: "https://arbitrum.drpc.org")!]),
    ]
    static let readOnly: Set<String> = ["eth_call", "eth_blockNumber", "eth_getBalance", "eth_getCode", "eth_getTransactionCount", "eth_getTransactionReceipt",
                                        "eth_getTransactionByHash", "eth_estimateGas", "eth_gasPrice", "eth_feeHistory", "eth_getBlockByNumber",
                                        "eth_getLogs", "eth_maxPriorityFeePerGas", "eth_getStorageAt"]
    weak var workspace: Workspace?
    private let rpc = SolanaRPC()

    init() {
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(source: ProviderScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "ihatecrypto")
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        bridge.browser = self
        Task { await PhishingList.shared.refresh() }
    }

    /// The open page's origin, as WebKit names it for the page's requests.
    private var origin: String? {
        URL(string: address).map { SiteCheck.origin(scheme: $0.scheme ?? "https", host: $0.host() ?? "", port: $0.port, path: $0.path) }
    }
    /// The open site has the wallet (Solana or EVM) in this session.
    var connectedHere: Bool { origin.map { connected.contains($0) || connectedEVM.contains($0) } ?? false }

    /// Takes the wallet away from the open site and reloads it, so the page forgets the address too.
    func disconnectHere() {
        guard let origin else { return }
        connected.remove(origin)
        connectedEVM.remove(origin)
        webView.reload()
    }

    func open(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if !t.contains("://") { t = "https://" + t }
        guard let url = URL(string: t) else { return }
        blocked = nil
        address = url.absoluteString
        if url.isFileURL { webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent()) }
        else { webView.load(URLRequest(url: url)) }
    }

    func pageChanged() {
        title = webView.title ?? ""
        if let url = webView.url { address = url.absoluteString; host = url.host ?? "" }
    }

    // MARK: Requests from the page

    /// Every call from a page. `origin` comes from WebKit, not from the page, so a page cannot claim another's.
    func handle(_ method: String, _ params: [String: Any], origin: String, host: String) async throws -> Any {
        if workspace?.ledgerActive == true {
            throw SiteError((method == "eth" ? "4100|" : "") + "The browser signs with ihatecrypto's own wallets for now: switch from the Ledger to use a site.")
        }
        guard let owner = workspace?.signerWallet?.solana else {
            throw SiteError("The ihatecrypto wallet isn't in secure storage: save the key via “Addresses from phrase…”.")
        }
        guard !PhishingList.shared.contains(host) else {
            throw SiteError((method == "eth" ? "4100|" : "") + "\(host) is on MetaMask's list of phishing sites: ihatecrypto gives it no wallet.")
        }
        let site = SiteCheck.check(host: host)
        // A site's signature is a move of its own: its Touch ID doesn't carry over to the next request.
        let signs = ["signMessage", "signTransaction", "signAndSendTransaction"].contains(method)
            || (method == "eth" && ["personal_sign", "eth_signTypedData_v4", "eth_sendTransaction"].contains(params["method"] as? String ?? ""))
        defer { if signs { workspace?.endSigningSession() } }
        switch method {
        case "eth":
            return try await ethereum(params["method"] as? String ?? "", params["params"] as? String ?? "[]", origin: origin, site: site)
        case "connect":
            if !connected.contains(origin) {
                if params["silent"] as? Bool == true { return NSNull() }
                guard await ask(.connect, origin: origin, site: site) else { throw SiteError("The user declined.") }
                connected.insert(origin)
            }
            return ["address": owner, "publicKey": try Base58.decode(owner).base64EncodedString()]
        case "disconnect":
            connected.remove(origin)
            return NSNull()
        case "signMessage":
            guard connected.contains(origin), let b64 = params["message"] as? String, let bytes = Data(base64Encoded: b64) else { throw SiteError("Connect the site first.") }
            let text = String(data: bytes, encoding: .utf8) ?? "(not text: \(bytes.count) bytes)"
            guard await ask(.message(text), origin: origin, site: site) else { throw SiteError("The user declined.") }
            let reply = try await SignerClient().send(.signSolanaMessage(message: bytes))
            guard reply.ok, let signature = reply.signatureBytes else { throw SiteError(XPCTradeSigner.reason(reply)) }
            return ["signature": signature.base64EncodedString()]
        case "signTransaction", "signAndSendTransaction":
            guard connected.contains(origin), let b64 = params["transaction"] as? String, let wire = Data(base64Encoded: b64) else { throw SiteError("Connect the site first.") }
            let send = method == "signAndSendTransaction"
            var review = try await review(wire, owner: owner)
            if let ws = workspace, ws.jevScreening, let key = ws.jevKey {
                review.jev = try? await JevReviewer.site(host: host.isEmpty ? self.host(origin) : host, title: title, programs: review.programNames, changes: review.changes, apiKey: key)
                if review.jev == nil { review.jevNote = "The second check didn't answer — the code checks decide." }
            } else {
                review.jevNote = "The second check isn't connected (Settings › Second check). The code checks decide."
            }
            guard await ask(.transaction(review, send: send), origin: origin, site: site), review.problems.isEmpty else { throw SiteError("Transaction declined.") }
            // Simulated again now (research E-4): the state can change in the seconds between the look and the signature.
            let again: TxReview
            do { again = try await self.review(wire, owner: owner) } catch {
                workspace?.reply("Site \(origin): nothing signed — ihatecrypto couldn't check it again after Sign (\(error.localizedDescription)). Ask the site for it again.", note: "browser")
                throw SiteError("Nothing signed: ihatecrypto couldn't check it again after Sign.")
            }
            func outflows(_ r: TxReview) -> [String: Decimal] { Dictionary(r.deltas.map { ($0.mint, $0.amount) }, uniquingKeysWith: +) }
            if let why = Self.recheck(again.problems, SimulationDrift.outflowsGrew(shown: outflows(review), now: outflows(again),
                                                                                   names: Dictionary(again.deltas.map { ($0.mint, $0.symbol) }, uniquingKeysWith: { a, _ in a }))) {
                workspace?.reply("Site \(origin): nothing signed — \(why) Ask the site for it again.", note: "browser")
                throw SiteError("Nothing signed: \(why)")
            }
            let reply = try await SignerClient().send(.signSolana(wire: wire, accounts: review.accounts, recipients: [], tokenOwners: review.tokenOwners,
                                                                  extraPrograms: review.unknownPrograms))
            guard reply.ok, let signed = reply.signedWire else { throw SiteError(XPCTradeSigner.reason(reply)) }
            // The signer must return the page's transaction with only our signature added.
            let prefix = 1 + 64
            guard signed.count == wire.count, signed.subdata(in: prefix..<signed.count) == wire.subdata(in: prefix..<wire.count) else {
                throw SiteError("What was signed isn't what was checked.")
            }
            let signature = signed.subdata(in: 1..<65)
            workspace?.reply("Site \(origin): transaction signed\(send ? " and sent" : "") — \(Base58.encode(signature).prefix(12))…", note: "browser")
            // A deposit on the site shows on the portfolio once it has landed.
            Task { [weak workspace] in
                try? await Task.sleep(for: .seconds(10))
                await workspace?.loadProtocols(force: true)
            }
            if send {
                _ = try await rpc.send(signed)
                return ["signature": signature.base64EncodedString()]
            }
            return ["signed": signed.base64EncodedString()]
        default:
            throw SiteError("ihatecrypto doesn't support \(method).")
        }
    }

    /// EIP-1193 requests. Answers are JSON text; errors are "code|message".
    private func ethereum(_ method: String, _ paramsJSON: String, origin: String, site: SiteCheck.Verdict) async throws -> String {
        guard let address = workspace?.signerWallet?.evm else { throw SiteError("4100|The ihatecrypto wallet isn't in secure storage.") }
        let args = (try? JSONSerialization.jsonObject(with: Data(paramsJSON.utf8))) as? [Any] ?? []
        let chain = evmChain[origin] ?? 42161
        func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed), as: UTF8.self) }
        func hex(_ s: EVMSignature) -> String { "0x" + s.r.hex + s.s.hex + String(format: "%02x", s.v) }
        switch method {
        case "eth_chainId": return try json("0x" + String(chain, radix: 16))
        case "net_version": return try json("\(chain)")
        case "eth_accounts": return try json(connectedEVM.contains(origin) ? [address] : [])
        case "eth_requestAccounts":
            if !connectedEVM.contains(origin) {
                guard await ask(.connectEVM, origin: origin, site: site) else { throw SiteError("4001|The user declined.") }
                connectedEVM.insert(origin)
            }
            return try json([address])
        case "wallet_switchEthereumChain":
            guard let id = (args.first as? [String: Any])?["chainId"] as? String, let n = UInt64(id.dropFirst(2), radix: 16), Self.evmRPC[n] != nil else {
                throw SiteError("4902|ihatecrypto works with Ethereum, Arbitrum and Base.")
            }
            evmChain[origin] = n
            return "null"
        case "personal_sign":
            guard connectedEVM.contains(origin), let raw = args.first as? String else { throw SiteError("4100|Connect the site first.") }
            let message = raw.hasPrefix("0x") ? (Data(hex: raw) ?? Data(raw.utf8)) : Data(raw.utf8)
            guard !PersonalMessage.isBlindHash(message) else { throw SiteError("4001|The site asks to sign a hash, not text: ihatecrypto doesn't sign that.") }
            guard await ask(.message(String(data: message, encoding: .utf8) ?? "\(message.count) bytes"), origin: origin, site: site) else { throw SiteError("4001|The user declined.") }
            let reply = try await SignerClient().send(.signPersonal(message: message))
            guard reply.ok, let s = reply.signature else { throw SiteError("4001|" + XPCTradeSigner.reason(reply)) }
            return try json(hex(s))
        case "eth_signTypedData_v4":
            guard connectedEVM.contains(origin), args.count >= 2 else { throw SiteError("4100|Connect the site first.") }
            let body: Data = if let s = args[1] as? String { Data(s.utf8) } else { try JSONSerialization.data(withJSONObject: args[1]) }
            let typed: TypedData
            do { typed = try TypedData.parse(body) } catch { throw SiteError("4200|\(error.localizedDescription)") }
            if let refusal = typed.refusal(owner: address) {
                // The model reads this line as ihatecrypto's own: the page's name for its type goes in cleaned and cut, as
                // the refusal's own words for the page's fields do (TypedData.plain, the 2026-11-15 review).
                workspace?.reply("Site \(origin) asked for a “\(typed.shownType)” signature. Declined — \(refusal)", note: "browser")
                throw SiteError("4001|" + refusal)
            }
            guard await ask(.typedData(typed), origin: origin, site: site) else { throw SiteError("4001|The user declined.") }
            let reply = try await SignerClient().send(.signTypedData(json: body))
            guard reply.ok, let s = reply.signature else { throw SiteError("4001|" + XPCTradeSigner.reason(reply)) }
            return try json(hex(s))
        case "eth_sign":
            throw SiteError("4200|eth_sign signs a hash blindly — ihatecrypto doesn't support it.")
        case "eth_signTransaction":
            throw SiteError("4200|ihatecrypto signs EVM transactions only when it also sends them (eth_sendTransaction).")
        case "eth_sendTransaction":
            guard connectedEVM.contains(origin), let p = args.first as? [String: Any] else { throw SiteError("4100|Connect the site first.") }
            guard let to = p["to"] as? String, Data(hex: to)?.count == 20 else { throw SiteError("4200|ihatecrypto doesn't sign contract creation.") }
            guard (p["from"] as? String)?.lowercased() ?? address.lowercased() == address.lowercased() else { throw SiteError("4100|The sender isn't your address.") }
            let data = Data(hex: (p["data"] ?? p["input"]) as? String ?? "0x") ?? Data()
            guard let value = Self.quantity(p["value"]) else { throw SiteError("4200|The amount is larger than ihatecrypto will sign.") }
            guard let url = Self.evmRPC[chain].flatMap(URL.init(string:)) else { throw SiteError("4901|No RPC for chain \(chain).") }
            let rpc = EVMRPC(url: url, chainId: chain)
            var review = await Self.evmReview(to: to, value: value, data: data, from: address, rpc: rpc, simulator: Self.evmSimulationRPC[chain])
            if let ws = workspace, ws.jevScreening, let key = ws.jevKey {
                review.jev = try? await JevReviewer.site(host: host(origin), title: title, programs: ["EVM \(chain): \(to)"], changes: review.lines + review.changes, apiKey: key)
            }
            guard await ask(.evmTransaction(review), origin: origin, site: site), review.problems.isEmpty else {
                if let refusal = review.problems.first { workspace?.reply("Site \(origin): EVM transaction declined — \(refusal)", note: "browser") }
                throw SiteError("4001|" + (review.problems.first ?? "The user declined."))
            }
            // Simulated again now (research E-4): what's signed may take no more, pay or allow no one else, give no other right.
            let again = await Self.evmReview(to: to, value: value, data: data, from: address, rpc: rpc, simulator: Self.evmSimulationRPC[chain])
            let drift = SimulationDrift.outflowsGrew(shown: review.simulation?.changes ?? [:], now: again.simulation?.changes ?? [:], names: again.names)
                ?? (again.recipients != review.recipients ? "it would pay or let spend other addresses than the window showed" : nil)
                ?? (again.simulation?.grants != review.simulation?.grants ? "it would hand out other rights than the window showed" : nil)
            if let why = Self.recheck(again.problems, drift) {
                workspace?.reply("Site \(origin): EVM transaction, nothing signed — \(why) Ask the site for it again.", note: "browser")
                throw SiteError("4001|Nothing signed: \(why)")
            }
            let nonce = try await rpc.nonce(address)
            let read = try await rpc.fees()
            // The fee is read again here, and this one is signed (the 2026-11-13 review): held to 1.5 times the window's
            // «Network fee up to» (SiteCheck.feeHeld). A window with no such line signs nothing, and evmReview shows none
            // without saying why.
            guard let fees = review.fee.flatMap({ SiteCheck.feeHeld(shown: $0, gas: again.gas, maxFee: read.maxFee, maxPriority: read.maxPriority) }) else {
                workspace?.reply("Site \(origin): EVM transaction, nothing signed — the window showed no network fee. Ask the site for it again.", note: "browser")
                throw SiteError("4001|Nothing signed: the window showed no network fee.")
            }
            let reply = try await SignerClient().send(.signEVMTransaction(chainId: chain, nonce: nonce, maxPriorityFee: fees.maxPriority, maxFee: fees.maxFee,
                                                                         gasLimit: again.gas, to: to, value: value, data: data,
                                                                         recipients: again.recipients))
            guard reply.ok, let raw = reply.signedRaw else { throw SiteError("4001|" + XPCTradeSigner.reason(reply)) }
            do {
                let hash = try await rpc.send(raw)
                workspace?.reply("Site \(origin): EVM transaction sent on chain \(chain) — \(hash.prefix(14))…", note: "browser")
                return try json(hash)
            } catch {
                throw SiteError("-32000|The network rejected the transaction: \(error.localizedDescription)")
            }
        case let m where Self.readOnly.contains(m):
            guard let url = Self.evmRPC[chain].flatMap(URL.init(string:)) else { throw SiteError("4901|No RPC for chain \(chain).") }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": m, "params": args])
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SiteError("4900|The RPC didn't respond.") }
            if let e = j["error"] as? [String: Any] { throw SiteError("-32000|\(e["message"] ?? "RPC error")") }
            return try json(j["result"] ?? NSNull())
        default:
            throw SiteError("4200|ihatecrypto doesn't support \(method).")
        }
    }

    /// The site's name for the second check. A local page's origin carries its file's path, which stays on this Mac.
    private func host(_ origin: String) -> String { URL(string: origin)?.host ?? (origin.hasPrefix("file://") ? "file://" : origin) }

    /// A JSON-RPC quantity ("0x…") as UInt64; nil when it does not fit.
    static func quantity(_ v: Any?) -> UInt64? {
        guard let s = v as? String, s.hasPrefix("0x") else { return v == nil ? 0 : (v as? NSNumber)?.uint64Value }
        return s == "0x" ? 0 : UInt64(s.dropFirst(2), radix: 16)
    }

    /// Why the second look after Sign stops a site's transaction: a refusal of its own, or how it drifted from the first.
    static func recheck(_ problems: [String], _ drift: String?) -> String? {
        problems.first.map { "checked again after Sign: \($0)" } ?? drift.map { "since you looked at it, \($0)." }
    }

    /// Decodes, names the token, simulates the balance changes and estimates gas. Problems mean «do not sign».
    /// `simulator`: the node that runs eth_simulateV1 (Browser.evmSimulationRPC), `rpc` when nil.
    static func evmReview(to: String, value: UInt64, data: Data, from: String, rpc: EVMRPC, simulator: EVMRPC? = nil) async -> EVMReview {
        let call = EVMCall.decode(data)
        var problems = [call.refusal(sender: from, chainId: rpc.chainId), EVMCall.targetRefusal(to: to, data: data, sender: from)].compactMap { $0 }
        let refusedByCall = !problems.isEmpty
        var lines: [String] = []
        // The same payees the signer checks: each foreign one needs the tick here and Touch ID there. A contract whose call
        // ihatecrypto can't read is allowed the same way: the signer asks with its address on the prompt, every time.
        var payees = call.payees(to: to, value: value, chainId: rpc.chainId)
        if let target = call.unreadTarget(to: to, chainId: rpc.chainId, site: true) { payees.append(target) }
        var recipients = Array(Set(payees.map { $0.lowercased() }.filter { $0 != from.lowercased() })).sorted()
        // The contract and everyone it pays or lets spend, asked of GoPlus Security (SlowMist's and ScamSniffer's data)
        // while it's simulated. ihatecrypto's own protocols and this wallet aren't asked.
        let ours = EVMCall.knownSpenders(chainId: rpc.chainId).union([from.lowercased()])
        let asked = Set([to.lowercased()] + recipients).subtracting(ours)
        async let scams = ScamList.shared.verdicts(asked, chainId: rpc.chainId)
        let native = rpc.chainId == 42161 || rpc.chainId == 1 || rpc.chainId == 8453 ? "ETH" : "coins"
        typealias Token = (address: String, symbol: String, decimals: Int?)
        func token(_ to: String) async -> Token {
            // The coin itself, as KyberSwap (0xeeee…) and Uniswap v4 (0x0) name it: no contract to ask.
            let to = to.lowercased()
            if to == EVMSimulation.native || to == UniswapV4.native { return (to, native, 18) }
            let symbol = (try? await rpc.call("eth_call", [["to": to, "data": "0x95d89b41"], "latest"]) as? String).flatMap { hex -> String? in
                guard let d = Data(hex: hex), d.count >= 96 else { return nil }
                let length = Int(d[d.startIndex + 63])
                // Whoever deployed it wrote it (the 2026-11-13 review): a line break, a bidi mark or a paragraph of text
                // rewrote the window's lines. Cleaned and cut to 12 characters, and one with nothing left is no name.
                let name = String(data: d.dropFirst(64).prefix(length), encoding: .utf8).map { Holding.plain($0, max: 12) }
                return name?.isEmpty == false ? name : nil
            } ?? "token \(to.prefix(8))…"
            return (to, symbol, ABI.decimals(try? await rpc.read(to, Data([0x31, 0x3c, 0xe5, 0x67]))))
        }
        // A token that doesn't answer decimals() (a revert, a node down, past 36) has no amount to show: 18 was guessed,
        // and 5,000,000 USDC read «0.000005 USDC». ihatecrypto doesn't sign an amount it can't show.
        func unknown(_ t: Token) {
            let why = "\(t.symbol) (\(t.address.prefix(6))…\(t.address.suffix(4))) didn't answer decimals(), so the amount is unknown. "
                + "ihatecrypto doesn't sign an amount it can't show — if the network was slow, ask the site to send it again."
            if !problems.contains(why) { problems.append(why) }
        }
        func amount(_ word: Data, _ decimals: Int) -> String {
            let n = word.reduce(Decimal(0)) { $0 * 256 + Decimal($1) }
            return Fmt.num(n / Decimal(sign: .plus, exponent: decimals, significand: 1), maxFraction: 6)
        }
        /// «5,000,000 USDC», or «an unknown amount of USDC (… of its smallest units)» and the refusal.
        func shown(_ units: Decimal, _ t: Token) -> String {
            guard let d = t.decimals else { unknown(t); return "an unknown amount of \(t.symbol) (\(units) of its smallest units)" }
            return "\(Fmt.num(units / Decimal(sign: .plus, exponent: d, significand: 1), maxFraction: 6)) \(t.symbol)"
        }
        func sum(_ word: Data, _ t: Token) -> String { shown(word.reduce(Decimal(0)) { $0 * 256 + Decimal($1) }, t) }
        switch call {
        case .plain:
            lines.append("Transfer \(Fmt.num(Decimal(value) / 1_000_000_000_000_000_000, maxFraction: 8)) \(native) to \(to).")
        case .approve(let spender, let a):
            let t = await token(to)
            lines.append("Allow \(spender) to spend up to \(sum(a, t)).")
        case .increaseAllowance(let spender, let a):
            let t = await token(to)
            lines.append("Allow \(spender) to spend up to \(sum(a, t)) more.")
        case .transfer(let r, let a):
            let t = await token(to)
            // A token names itself (the 2026-11-13 review): a look-alike «USDC» read the same as the real one. Its contract
            // is named, whole, unless ihatecrypto knows it at this address on this network: its WETH, the network's own
            // dollar (Robinhood's USDG, Tempo's USDC), or one of the five dollars (Stablecoins.byNetwork).
            let known = t.address == UniswapV2.on(rpc.chainId)?.weth
                || EVMNetwork.all.contains { $0.rpc.chainId == rpc.chainId && ($0.usdc.lowercased() == t.address || Stablecoins.isGenuine(t.address, on: $0.key)) }
            lines.append("Transfer \(sum(a, t))\(known ? "" : ", the token at \(to),") to \(r).")
        case .nftTransfer(let f, let r):
            lines.append("Move NFTs of \(to) from \(f.lowercased() == from.lowercased() ? "this wallet" : f) to \(r).")
        case .delegation(let d, let on):
            lines.append(on ? "Let \(d) manage your positions or move your tokens in \(to)." : "Revoke \(d)'s rights in \(to).")
        case .transferFrom(let f, let r, let a):
            let t = await token(to)
            lines.append("Move \(sum(a, t)) from \(f) to \(r).")
        case .setApprovalForAll(let op, let on):
            lines.append("\(on ? "Rights to all NFTs" : "Revoke NFT rights") for \(op).")
        case .permit:
            lines.append("Call to permit (permission to spend).")
        case .swap(let r, let terms):
            // What it trades, from the calldata the signer reads too: the amounts its own prompt then names.
            var trade = ""
            if let terms {
                let out = sum(terms.amountOut, await token(terms.buys))
                var sold = "the \(native) sent with it"
                if let amount = terms.amountIn, let sells = terms.sells { sold = sum(amount, await token(sells)) }
                trade = terms.exactIn ? " of \(sold) for at least \(out)" : " of at most \(sold) for \(out)"
            }
            // Tempo's exchange pays its caller, and its swap is read as one (EVMCall.decode).
            let tempo = to.lowercased() == Tempo.exchange
            lines.append("\(tempo ? "Tempo exchange" : "Uniswap") swap\(trade) paying \(tempo || r.lowercased() == from.lowercased() ? "this wallet" : r).")
        case .kyberSwap(let k):
            let t = await token(k.srcToken)
            lines.append("KyberSwap swap of \(sum((try? ABI.word(k.amount)) ?? Data(count: 32), t)) paying \(k.dstReceiver.lowercased() == from.lowercased() ? "this wallet" : k.dstReceiver)\(k.feeReceivers.isEmpty ? "" : ", a fee to \(k.feeReceivers.joined(separator: ", "))").")
        case .borrow(let asset, let a, let owner):
            let t = await token(asset)
            lines.append("Borrow \(sum(a, t)) from \(to), the debt on \(owner.lowercased() == from.lowercased() ? "this wallet" : owner).")
        case .repay(let asset, let a, let owner):
            let t = await token(asset)
            lines.append("Repay \(a.allSatisfy { $0 == 0xff } ? "all the \(t.symbol)" : sum(a, t)) debt of \(owner.lowercased() == from.lowercased() ? "this wallet" : owner) to \(to).")
        case .multisigExec:
            // Named as the signer names it: a multisig's move only at a multisig it signed for, else that contract's call
            // in a multisig's form, asked about as one (the 2026-11-15 review).
            lines.append("This would " + call.summary(chainId: rpc.chainId, to: to, value: value) + ".")
        case .cctpBurn(let r, let domain, let a):
            lines.append("Circle's CCTP: burn \(amount(a, 6)) USDC here to mint on \(CCTP.chainName(domain)) to \(r.map { $0.lowercased() == from.lowercased() ? "this wallet" : $0 } ?? "a non-EVM account").")
        case .oftSend(let r, let eid, let a, let plain, _):
            let known = USDT0.on(rpc.chainId)?.oft == to.lowercased()
            lines.append("LayerZero: send \(known ? "\(amount(a, 6)) USDT" : "tokens of \(to)") to \(r.map { $0.lowercased() == from.lowercased() ? "this wallet" : $0 } ?? "an account that can't be read") on \(USDT0.networkName(eid: eid))\(plain ? "" : ", with options or a message of its own").")
        case .v4Swap(let s):
            let (a, b) = (await token(s.currencyIn), await token(s.currencyOut))
            lines.append("Uniswap v4 swap: \(shown(s.amountIn, a)) for at least \(shown(s.amountOutMinimum, b)), paid to this wallet.")
        case .permit2Approve(let contract, let spender, let a, let expiration):
            let t = await token(contract)
            lines.append("Allow \(spender) to spend up to \(sum(a, t)) through Permit2, until \(Fmt.date(Date(timeIntervalSince1970: TimeInterval(expiration)))).")
        case .vault(let r, let owner):
            lines.append("Vault \(owner == nil ? "deposit" : "withdrawal") crediting \(r.lowercased() == from.lowercased() ? "this wallet" : r).")
        case .lending(let b):
            lines.append("Lending pool call (Aave supply or withdraw) crediting \(b.lowercased() == from.lowercased() ? "this wallet" : b).")
        case .claim(let users):
            lines.append("Merkl rewards claim paying \(users.allSatisfy { $0.lowercased() == from.lowercased() } ? "this wallet" : users.joined(separator: ", ")).")
        case .wrap:
            lines.append("Wrap \(Fmt.num(Decimal(value) / 1_000_000_000_000_000_000, maxFraction: 8)) \(native) into its token at \(to)\((EVMCall.wrap.payees(to: to, value: value, chainId: rpc.chainId).isEmpty ? ", the network's own WETH" : " — not this network's WETH")).")
        case .unwrap(let a):
            // withdraw(uint256) on any other contract is in its own units, not WETH's 18 decimals.
            lines.append(to.lowercased() == UniswapV2.on(rpc.chainId)?.weth ? "Unwrap \(amount(a, 18)) W\(native) into \(native)."
                         : "Call withdraw(uint256) on \(to) with \(a.reduce(Decimal(0)) { $0 * 256 + Decimal($1) }) of its units — not this network's WETH.")
        case .contract(let selector):
            lines.append("Contract call \(to), function \(selector)\(value > 0 ? ", with \(Fmt.num(Decimal(value) / 1_000_000_000_000_000_000, maxFraction: 8)) \(native)" : "").")
        }
        var changes: [String] = []
        // Coins and tokens, never dollars: Fmt.usd showed 0.004 WBTC as «$0.00».
        func moved(_ d: Decimal) -> String { (d > 0 ? "+" : d < 0 ? "−" : "") + Fmt.num(abs(d), maxFraction: 8) }
        var simulation: EVMSimulation?, names = [EVMSimulation.native: native]
        do {
            let sim = try await (simulator ?? rpc).simulate(from: from, to: to, value: value, data: data)
            simulation = sim
            if let revert = sim.revert { problems.append("Simulation: the call would revert — \(revert)") }
            for (asset, delta) in sim.changes.sorted(by: { $0.key < $1.key }) {
                if asset == EVMSimulation.native { changes.insert("\(native): \(moved(delta / 1_000_000_000_000_000_000))", at: 0); continue }
                let t = await token(asset)
                let nft = sim.nfts.contains(asset)
                let name = "\(t.symbol)\(nft ? " NFT" : "") (\(asset.prefix(6))…\(asset.suffix(4)))"
                names[asset] = name
                // An NFT counts pieces; a token without decimals() moves an amount nobody can show.
                if nft { changes.append("\(name): \(moved(delta))") }
                else if let d = t.decimals { changes.append("\(name): \(moved(delta / Decimal(sign: .plus, exponent: d, significand: 1)))") }
                else { changes.append("\(name): \(delta < 0 ? "loses" : "gains") \(shown(abs(delta), t))") }
            }
            if sim.revert == nil, changes.isEmpty { changes.append("None of your balances change.") }
            // Rights the call hands out that only its events show (research E-3). Only the contract the wallet calls itself
            // can log a new right of the wallet's: everywhere else the wallet isn't msg.sender, and an Approval of its there
            // is what's left of an old allowance after a transferFrom (OpenZeppelin before 5 logs it). Rights over everything,
            // credit, ownership and anything unlimited are refused. A limited approve to an address the calldata didn't name
            // becomes a recipient: allowed here by the tick and in person by Touch ID, which names it.
            let known = EVMCall.knownSpenders(chainId: rpc.chainId)
            let rights = ["approve": "spending", "nft": "an NFT", "all": "all NFTs", "permit2": "Permit2 spending", "operator": "operator",
                          "authorization": "authorization", "credit": "borrowing", "ownership": "ownership"]
            for g in sim.grants where g.asset == to.lowercased() && g.to.lowercased() != from.lowercased() {
                let who = g.to.lowercased()
                let asset = if let n = names[g.asset] { n } else { "\(await token(g.asset).symbol) (\(g.asset.prefix(6))…\(g.asset.suffix(4)))" }
                if g.unlimited || ["all", "operator", "authorization", "credit", "ownership"].contains(g.kind) {
                    // A call refused by its calldata already says so: the events would only repeat it.
                    let why = "The simulation shows it gives \(who) \(g.unlimited && ["approve", "permit2", "credit"].contains(g.kind) ? "unlimited " : "")\(rights[g.kind] ?? g.kind) rights over your \(asset). Refused."
                    if !refusedByCall, !problems.contains(why) { problems.append(why) }
                } else if !known.contains(who), !recipients.contains(who) {
                    lines.append("Allow \(who) to spend from \(asset) (\(g.kind)): seen in the simulation, not in the call.")
                    recipients.append(who)
                }
            }
        } catch {
            // No simulation, no signature (research E-4): the chat refuses the same way. Short of gas is said as it is
            // (EVMRPC.shortOfGas), with what to do: asking again in a minute wouldn't help.
            changes.append("Not simulated.")
            if error.localizedDescription.hasPrefix("Not enough") { problems.append(error.localizedDescription) } else {
            problems.append("\(EVMRPC.names[rpc.chainId] ?? "Network \(rpc.chainId)")'s node couldn't simulate it (\(error.localizedDescription)), "
                            + "and ihatecrypto signs nothing it hasn't simulated. Ask the site to send it again in a minute.")
            }
        }
        // A report blocks, a silence is said: GoPlus doesn't know every drainer, so nothing here says «clean».
        var verdicts = await scams
        verdicts.merge(await ScamList.shared.verdicts(Set(recipients).subtracting(asked).subtracting(ours), chainId: rpc.chainId)) { $1 }
        for (a, v) in verdicts.sorted(by: { $0.key < $1.key }) {
            if case .reported(let why) = v { problems.append("\(a): \(why.en). ihatecrypto doesn't sign for it.") }
        }
        if verdicts.values.contains(.unchecked) { lines.append("Scam check: GoPlus Security didn't answer this time.") }
        var gas: UInt64 = 0, fee: Decimal?
        if problems.isEmpty {
            do {
                gas = try await rpc.estimateGas(from: from, to: to, value: value, data: data) * 12 / 10
                // No fee to show is no Sign: the fee signed later is held to this line.
                let fees = try await rpc.fees()
                let most = Decimal(gas) * Decimal(fees.maxFee)
                lines.append("Network fee up to \(Fmt.num(most / 1_000_000_000_000_000_000, maxFraction: 8)) \(native).")
                fee = most
            } catch {
                problems.append("Couldn't estimate gas or read the network fee: \(error.localizedDescription)")
            }
        }
        return EVMReview(chain: rpc.chainId, to: to, value: value, data: data, lines: lines, changes: changes, recipients: recipients, gas: gas,
                         problems: problems, simulation: simulation, names: names, fee: fee)
    }

    private func ask(_ kind: SiteRequest.Kind, origin: String, site: SiteCheck.Verdict) async -> Bool {
        #if DEBUG
        // `-browserAutoApprove YES` (Debug builds): only for local test pages, and never over a refusal.
        if UserDefaults.standard.bool(forKey: "browserAutoApprove"), origin.hasPrefix("file://") {
            if case .transaction(let r, _) = kind { return r.problems.isEmpty }
            if case .evmTransaction(let r) = kind { return r.problems.isEmpty }
            return true
        }
        // `-browserAutoConnect YES`: local test pages only, connect and text only — transactions still ask.
        if UserDefaults.standard.bool(forKey: "browserAutoConnect"), origin.hasPrefix("file://") {
            if case .transaction = kind {} else { return true }
        }
        #endif
        // One request at a time: a page can't swap the one the user is reading for another. A second one is declined.
        guard pending == nil else { return false }
        return await withCheckedContinuation { continuation in
            pending = SiteRequest(origin: origin, site: site, kind: kind, answer: continuation)
        }
    }

    /// The user's answer to the request with this id, the one the sheet showed; any other is left alone.
    func answer(_ yes: Bool, to id: UUID) {
        guard let request = pending, request.id == id else { return }
        pending = nil
        request.answer.resume(returning: yes)
    }

    // MARK: Transaction review

    /// Programs, the guard's verdict and the simulated change of every balance of ours the transaction touches.
    func review(_ wire: Data, owner: String) async throws -> TxReview {
        let message = try SolanaMessage.parse(transaction: wire)
        let accounts = try await rpc.resolveAccounts(message)
        let programs = Set(message.instructions.compactMap { $0.programIndex < accounts.count ? accounts[$0.programIndex] : nil })
        let unknown = programs.filter { SolanaGuard.knownPrograms[$0] == nil }.sorted()
        var allowed = SolanaGuard.knownPrograms
        for p in unknown { allowed[p] = "unknown program \(p.prefix(6))…" }
        let (tokens, rights) = try await tokenAccounts(owner)
        let touched = tokens.filter { accounts.contains($0.key) }
        let owners = touched.mapValues { _ in owner }
        let verdict = SolanaGuard.check(message, accounts: accounts,
                                        policy: SolanaPolicy(owner: owner, programs: allowed, trustLookupTables: false), tokenOwners: owners)
        let solBefore = try await rpc.balance(owner)
        // Every other account it may write too: one it opens as the wallet's token account is checked for rights like ours.
        var watch = [owner] + touched.keys.sorted()
        for a in message.writable(accounts) where !watch.contains(a) { watch.append(a) }
        let simulation = try await rpc.simulate(wire, watch: watch, sigVerify: false)
        var problems = verdict.problems
        var balances = Balances()
        // What it can cost (the 2026-11-13 review): the fee its signatures and its own Compute Budget set and, added below,
        // the rent of each token account it opens for the wallet, at the node's rate for its size (one read each). SOL
        // leaving past that is sent, not a fee.
        // With no limit of its own the network charges by the steps (SolanaGuard.defaultUnits): the same number the
        // signer's cap counts, so the fee shown is the fee held to (the 2026-11-15 review).
        var cost = SiteCheck.solanaFee(signatures: message.requiredSignatures, budget: message.instructions
            .filter { $0.programIndex < accounts.count && accounts[$0.programIndex] == SolanaGuard.computeBudget }.map(\.data),
            unset: SolanaGuard.defaultUnits(programs: message.instructions.map { $0.programIndex < accounts.count ? accounts[$0.programIndex] : "" }))
        if let error = simulation.error {
            problems.append("Simulation failed: \(error).")
        } else {
            for (address, r) in simulation.rights where r.owner == owner && tokens[address] == nil {
                cost += (try? await rpc.rentMinimum(bytes: r.space)) ?? 0
            }
            balances = Self.balances(owner: owner, solBefore: solBefore, touched: touched, after: simulation.after)
            problems += balances.problems
            // Rights no balance shows (research E-1): the wallet handed to a program, a token account's new owner or delegate.
            problems += SolanaGuard.rightsProblems(owner: owner, before: rights.filter { touched[$0.key] != nil }, after: simulation.rights,
                                                   names: touched.mapValues { Self.symbol($0.mint) })
        }
        // Programs ihatecrypto knows by name but doesn't sign for without asking are named, still marked as not on its list.
        let named = programs.sorted().map { p in
            (name: SolanaGuard.knownPrograms[p] ?? "\(p.prefix(4))…\(p.suffix(4))", known: SolanaGuard.knownPrograms[p] != nil)
        }
        // One line per kind of check: an instruction repeated to the same program said the same thing twice.
        var seen = Set<String>()
        var review = TxReview(wire: wire, accounts: accounts, tokenOwners: owners, unknownPrograms: unknown,
                              programNames: named.map { $0.known ? $0.name : "\($0.name) (not on ihatecrypto's list)" },
                              checks: verdict.checks.filter { seen.insert($0).inserted }, problems: problems)
        review.deltas = balances.deltas
        review.closed = balances.closed
        review.rentBack = balances.rentBack
        review.feeAndRent = Decimal(cost) / 1_000_000_000
        review.programs = named
        return review
    }

    struct Balances {
        var deltas: [(symbol: String, mint: String, amount: Decimal)] = []
        var closed: Set<Int> = []
        var rentBack: Decimal = 0
        var problems: [String] = []
    }

    /// Each balance of ours after the simulation against before. The node answers null for an account the transaction
    /// closes: it holds nothing, so all its tokens leave, and the rent it held may come back as SOL. An account missing
    /// from the answer is a refusal: what happens to it isn't known, and guessing «unchanged» hid a drain.
    static func balances(owner: String, solBefore: UInt64, touched: [String: (mint: String, amount: UInt64, decimals: Int, lamports: UInt64)],
                         after: [String: (lamports: UInt64, token: UInt64?)]) -> Balances {
        var b = Balances()
        func unknown(_ coin: String) -> String { "The simulation didn't return the balance of \(coin): ihatecrypto can't show what this transaction does to it." }
        if let sol = after[owner] {
            b.deltas.append(("SOL", TxReview.nativeSOL, (Decimal(sol.lamports) - Decimal(solBefore)) / 1_000_000_000))
        } else {
            b.problems.append(unknown("SOL"))
        }
        for (address, t) in touched.sorted(by: { $0.key < $1.key }) {
            guard let now = after[address] else { b.problems.append(unknown(symbol(t.mint))); continue }
            // No lamports left: closed. Lamports but no token amount (not readable as a token account): emptied, never «closes».
            let closes = now.token == nil && now.lamports == 0
            // A wSOL account's lamports are its wrapped SOL plus the rent: only the rent is rent.
            if closes { b.rentBack += Decimal(t.lamports - (t.mint == SpotAsset.all[0].mint ? min(t.amount, t.lamports) : 0)) / 1_000_000_000 }
            let delta = (Decimal(now.token ?? 0) - Decimal(t.amount)) / Decimal(sign: .plus, exponent: t.decimals, significand: 1)
            guard delta != 0 else { continue }
            if closes { b.closed.insert(b.deltas.count) }
            b.deltas.append((symbol(t.mint), t.mint, delta))
        }
        return b
    }

    private static func symbol(_ mint: String) -> String {
        if mint == "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v" { return "USDC" }
        if mint == SpotAsset.all[0].mint { return "wSOL" }
        if let a = SpotAsset.all.first(where: { $0.mint == mint }) { return a.symbol }
        return "token \(mint.prefix(6))…"
    }

    /// Our token accounts, classic SPL and Token-2022 alike (the guard lets both run, so a drain through either shows):
    /// address → mint, raw amount, decimals, the lamports it holds as rent; and who has a say over each before the move.
    private func tokenAccounts(_ owner: String) async throws
        -> (accounts: [String: (mint: String, amount: UInt64, decimals: Int, lamports: UInt64)], rights: [String: SolanaAccountRights]) {
        var items: [[String: Any]] = []
        for program in [SPL.tokenProgram, SPL.token2022Program] {
            let r = try await rpc.call("getTokenAccountsByOwner", [owner, ["programId": program], ["encoding": "jsonParsed", "commitment": "finalized"]]) as? [String: Any]
            items += r?["value"] as? [[String: Any]] ?? []
        }
        var out: [String: (String, UInt64, Int, UInt64)] = [:]
        var rights: [String: SolanaAccountRights] = [:]
        for item in items {
            guard let address = item["pubkey"] as? String, let account = item["account"] as? [String: Any],
                  let info = (((account["data"] as? [String: Any])?["parsed"] as? [String: Any])?["info"] as? [String: Any]),
                  let mint = info["mint"] as? String, let amount = info["tokenAmount"] as? [String: Any] else { continue }
            out[address] = (mint, UInt64(amount["amount"] as? String ?? "0") ?? 0, (amount["decimals"] as? NSNumber)?.intValue ?? 0,
                            (account["lamports"] as? NSNumber)?.uint64Value ?? 0)
            rights[address] = SolanaRPC.rights(account)
        }
        return (out, rights)
    }

    /// WebKit's side: page messages in, answers out as the promise's value or error.
    final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
        weak var browser: Browser?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
            guard let browser, message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let method = body["method"] as? String else {
                return (nil, "Request not accepted.")
            }
            let o = message.frameInfo.securityOrigin
            // A local page has no host: the path of the frame's own file, from WebKit too, tells one from another.
            let origin = SiteCheck.origin(scheme: o.protocol, host: o.host, port: o.port > 0 ? o.port : nil, path: message.frameInfo.request.url?.path ?? "")
            do {
                return (try await browser.handle(method, body["params"] as? [String: Any] ?? [:], origin: origin, host: o.host), nil)
            } catch {
                return (nil, error.localizedDescription)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { browser?.loadError = nil; browser?.pageChanged() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            browser?.loadError = "The page process crashed; press Reload."
            FileHandle.standardError.write(Data("ihatecrypto browser: web content process terminated\n".utf8))
        }

        private func failed(_ error: Error) {
            let e = error as NSError
            // Cancelled loads (a redirect replaced them) are not failures.
            guard e.code != NSURLErrorCancelled else { return }
            browser?.loadError = "The page didn't load: \(e.localizedDescription) (\(e.domain) \(e.code))"
            FileHandle.standardError.write(Data("ihatecrypto browser: \(browser?.loadError ?? "")\n".utf8))
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { browser?.pageChanged() }

        /// A page on MetaMask's phishing list never loads: not by a link, a redirect or a new window.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard navigationAction.targetFrame?.isMainFrame != false, let host = navigationAction.request.url?.host(),
                  PhishingList.shared.contains(host) else { return .allow }
            browser?.blocked = host
            FileHandle.standardError.write(Data("ihatecrypto browser: blocked \(host) (phishing list)\n".utf8))
            return .cancel
        }
    }

    func attachDelegate() { webView.navigationDelegate = bridge }
}

struct SiteError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Window

struct BrowserView: View {
    @Environment(Workspace.self) private var ws
    @State private var typed = ""
    /// Its own window; false inside the panel on the canvas (WebPanel.swift).
    var window = true

    var body: some View {
        let browser = ws.browser
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }.buttonStyle(.hoverIcon)
                Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.hoverIcon)
                siteBadge(SiteCheck.check(host: browser.host))
                TextField("Site address", text: $typed)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.fill.tertiary))
                    .onSubmit { browser.open(typed) }
                if browser.connectedHere {
                    Button { browser.disconnectHere() } label: { Label("Connected · Disconnect", systemImage: "link") }
                        .buttonStyle(.plain).font(.ui(11, .semibold)).foregroundStyle(Brand.profit)
                        .help("The site sees your wallet's address this session. Disconnect takes it away and reloads the page.")
                }
                Text(ws.signerWallet.map { "wallet \($0.solana.prefix(4))…\($0.solana.suffix(4))" } ?? "no key")
                    .font(.ui(10)).foregroundStyle(.secondary)
            }
            .padding(10)
            if let host = browser.blocked {
                Label("\(host) is on MetaMask's list of phishing sites, so ihatecrypto didn't open it and offers it no wallet. If you typed it, check the address letter by letter.",
                      systemImage: "hand.raised.fill")
                    .font(.ui(12, .semibold)).foregroundStyle(Brand.blockedInk)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(Brand.blockedTint)
            }
            if let error = browser.loadError {
                Text(error).font(.ui(10)).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 6)
            }
            WebViewHost(webView: browser.webView)
        }
        .frame(minWidth: window ? 900 : nil, minHeight: window ? 700 : nil)
        .onAppear {
            browser.workspace = ws
            browser.attachDelegate()
            // `-openBrowser <url>` (AppMain): the page a check opens the browser on. Never read in a release.
            #if DEBUG
            let page = UserDefaults.standard.string(forKey: "openBrowser") ?? browser.address
            #else
            let page = browser.address
            #endif
            if browser.webView.url == nil { browser.open(page) }
            typed = browser.address
        }
        .onChange(of: browser.address) { typed = browser.address }
        .sheet(item: Binding(get: { browser.pending }, set: { if $0 == nil, let shown = browser.pending { browser.answer(false, to: shown.id) } })) { request in
            ApprovalSheet(request: request) { browser.answer($0, to: request.id) }
        }
    }

    @ViewBuilder private func siteBadge(_ verdict: SiteCheck.Verdict) -> some View {
        switch verdict {
        case .known: Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("Known site")
        case .lookalike(let real): Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red).help("Looks like \(real), but it's a different address")
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.orange).help("Unfamiliar site: check the address")
        case .local: Image(systemName: "doc").foregroundStyle(.secondary)
        }
    }
}

struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// What the site asks for, in words, with the simulated effect of a transaction. Refusals cannot be overridden.
/// A transaction reads top to bottom: what leaves and arrives (with dollars), what it calls, what was checked, and only
/// then what still needs the user's word — the programs not on ihatecrypto's list, a second check's warning.
struct ApprovalSheet: View {
    @Environment(Workspace.self) private var ws
    let request: SiteRequest
    let decide: (Bool) -> Void
    @State private var allowUnknown = false
    @State private var trustLookalike = false
    @State private var acknowledgeJev = false
    @State private var showChecks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if case .lookalike(let real) = request.site {
                banner("The address looks like \(real), but it's a different site — a common phishing trick.", "exclamationmark.octagon.fill",
                       ink: Brand.blockedInk, tint: Brand.blockedTint)
                Toggle("I understand this isn't \(real)", isOn: $trustLookalike)
            }
            switch request.kind {
            case .connect:
                grants([("eye", "Sees your Solana address"), ("lock.shield", "Can't get anything signed without a separate confirmation")])
            case .connectEVM:
                grants([("eye", "Sees your EVM address, which is also your Hyperliquid address"),
                        ("hand.raised", "ihatecrypto never signs token spending permissions (Permit)")])
            case .evmTransaction(let r):
                card(title: "What it does") { ForEach(r.lines, id: \.self) { line($0) } }
                card(title: "Your balances (simulated)") { ForEach(r.changes, id: \.self) { line($0) } }
                secondCheck(r.jev, nil)
                if !r.problems.isEmpty {
                    refused(r.problems)
                } else if r.recipients == [r.to.lowercased()], case .contract = EVMCall.decode(r.data) {
                    ask("ihatecrypto can't read what this contract does",
                        "\(r.to.prefix(10))…\(r.to.suffix(6)) — check it on the site. The signer asks for \(Presence.name) each time for a call it can't read.",
                        toggle: "Allow this contract", isOn: $allowUnknown)
                } else if !r.recipients.isEmpty {
                    ask("Money, or the right to spend it, goes to an address that isn't yours",
                        r.recipients.map { "\($0.prefix(10))…\($0.suffix(6))" }.joined(separator: ", ") + " — check it on the site. The signer asks for \(Presence.name) for a new one.",
                        toggle: "Send to this address", isOn: $allowUnknown)
                }
                note("Simulated on the latest block, before the network fee. A token names itself — check its address. The signer decodes the call again.")
            case .typedData(let t):
                // The page's strings as the signer's prompt prints them (TypedData.plain): drawn as sent, a line break in a
                // type's name was a second line here and a bidi mark turned the site's name around, and the prompt that
                // came next said something else (the 2026-11-15 review). A value has room here, so more of it than there.
                let lines = t.lines(value: 200)
                Text("\(t.shownType) for “\(t.shownDomain)”, chain \(TypedData.plain(t.chainId, 20))").font(.ui(12, .semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(lines.indices, id: \.self) { i in
                            Text(lines[i]).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
                note("The signer computes the hash to sign from this same data. It rejects nested structures and token permissions.")
            case .message(let text):
                Text("Text to sign").font(.ui(10, .semibold)).foregroundStyle(.secondary)
                ScrollView { Text(text).font(.system(.callout, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 140)
                note("Signing text doesn't move money. The signer rejects the “text” if it's a hidden transaction.")
            case .transaction(let r, let send):
                if let lead = r.summary { Text(lead).font(.ui(16, .semibold)).fixedSize(horizontal: false, vertical: true) }
                if !r.deltas.isEmpty { card(title: "Your balances (simulated)") { ForEach(r.deltas.indices, id: \.self) { delta($0, in: r) } } }
                calls(r.programs)
                checks(r.checks.filter { !$0.hasPrefix("Calls unknown program") })
                secondCheck(r.jev, r.jevNote)
                if !r.problems.isEmpty {
                    refused(r.problems)
                } else if !r.unknownPrograms.isEmpty {
                    let names = r.programs.filter { !$0.known }.map(\.name)
                    ask("\(list(names)) \(names.count == 1 ? "isn't" : "aren't") on ihatecrypto's list",
                        "Signing calls \(names.count == 1 ? "it" : "them") the way the site built the transaction; the balances above are the simulated result.",
                        toggle: "Allow \(names.count == 1 ? "it" : "them") for this one transaction", isOn: $allowUnknown)
                }
                note(send ? "After signing, ihatecrypto sends the transaction to the network." : "The site gets the signed transaction and sends it itself.")
            }
            HStack(spacing: 10) {
                Spacer()
                Button { decide(false) } label: { pill("Decline", ink: .primary, fill: Color.primary.opacity(0.07)) }
                    .keyboardShortcut(.cancelAction)
                Button { decide(true) } label: { pill(approveTitle, ink: Brand.onAccent, fill: Brand.accent) }
                    .keyboardShortcut(.defaultAction).disabled(!canApprove).opacity(canApprove ? 1 : 0.4)
            }
            .buttonStyle(.plain).pointerStyle(.link)
        }
        .font(.ui(13))
        .padding(24)
        .frame(width: 520)
    }

    /// The site, how ihatecrypto knows it, and the network the request is for.
    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(host.prefix(1).uppercased()).font(.ui(22, .heavy))
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.fill.tertiary))
            VStack(alignment: .leading, spacing: 3) {
                Text(heading.uppercased()).font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(host).font(.ui(20, .heavy)).lineLimit(1).truncationMode(.middle)
                    switch request.site {
                    case .known: chip("Known site", "checkmark.seal.fill", ink: Brand.profit, tint: Brand.profit.opacity(0.12))
                    case .unknown: chip("Unfamiliar site", "questionmark.circle.fill", ink: Brand.jevInk, tint: Brand.jevTint)
                    case .lookalike: chip("Lookalike", "exclamationmark.octagon.fill", ink: Brand.blockedInk, tint: Brand.blockedTint)
                    case .local: EmptyView()
                    }
                }
                // The whole origin too: a phishing copy differs in what the big line leaves out.
                Text(request.origin).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if let network {
                HStack(spacing: 5) {
                    TokenLogo(name: network.logo, size: 14)
                    Text(network.name).font(.ui(11, .semibold))
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(.fill.tertiary))
            }
        }
    }

    private var network: (name: String, logo: String)? {
        switch request.kind {
        case .connect, .message, .transaction: ("Solana", "sol")
        case .evmTransaction(let r): (["1": "Ethereum", "42161": "Arbitrum", "8453": "Base"]["\(r.chain)"] ?? "chain \(r.chain)", "eth")
        case .typedData, .connectEVM: nil
        }
    }

    /// The grey line under a row: that a token's account closes with all of it, or what fee-sized SOL pays or brings back.
    private func rowNote(_ i: Int, in r: TxReview) -> String? {
        let d = r.deltas[i]
        if r.closed.contains(i) { return "all of it — the account closes" }
        guard r.feeLike(d) else { return nil }
        if d.amount < 0 { return "network fee and rent for new accounts" }
        let names = r.closed.sorted().map { r.deltas[$0].symbol }
        return names.isEmpty ? "rent back from a closed token account, less the fee"
            : "rent back from the closed \(list(names)) account\(names.count > 1 ? "s" : ""), less the fee"
    }

    private func delta(_ i: Int, in r: TxReview) -> some View {
        let d = r.deltas[i], sol = d.symbol == "SOL" || d.symbol == "wSOL"
        let price: Decimal? = Stablecoins.isDollar(d.symbol) ? 1
            : sol ? ws.markets["SOL"]?.markPx : ws.holdings.first { $0.contract == d.mint }?.price
        return HStack(spacing: 10) {
            TokenLogo(name: sol ? "sol" : d.symbol.lowercased(), size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.symbol).font(.ui(13, .semibold))
                if let note = rowNote(i, in: r) { Text(note).font(.ui(10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text((d.amount > 0 ? "+" : "−") + Fmt.num(abs(d.amount), maxFraction: 6)).font(.ui(14, .bold)).monospacedDigit()
                    .foregroundStyle(r.feeLike(d) ? Color.primary : d.amount > 0 ? Brand.profit : Brand.loss)
                if let price { Text("≈ \(Fmt.usd(abs(d.amount) * price))").font(.ui(10)).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
        .padding(.vertical, 2)
    }

    /// The programs it calls: the ones that do the work by name (amber when not on ihatecrypto's list), Solana's own
    /// plumbing on one quiet line.
    private func calls(_ programs: [(name: String, known: Bool)]) -> some View {
        let infra: Set<String> = ["System", "Compute Budget", "SPL Token", "Associated Token", "Address Lookup Table"]
        let work = programs.filter { !infra.contains($0.name) }
        let plumbing = programs.filter { infra.contains($0.name) }.map(\.name)
        return card(title: "It calls") {
            ForEach(work.indices, id: \.self) { i in
                HStack(spacing: 8) {
                    Image(systemName: work[i].known ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(work[i].known ? Brand.profit : Brand.jevInk).font(.system(size: 12))
                    Text(work[i].name).font(.ui(13, .semibold))
                    Spacer(minLength: 8)
                    Text(work[i].known ? "on ihatecrypto's list" : "not on ihatecrypto's list").font(.ui(10)).foregroundStyle(.secondary)
                }
            }
            if !plumbing.isEmpty {
                Text("and Solana's own: " + plumbing.joined(separator: ", ")).font(.ui(11)).foregroundStyle(.secondary)
            }
        }
    }

    /// What the code checked, folded to one line until asked.
    @ViewBuilder private func checks(_ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button { withAnimation(.easeOut(duration: 0.15)) { showChecks.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(Brand.profit)
                        Text("\(items.count) \(items.count == 1 ? "check" : "checks") passed").font(.ui(12, .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showChecks ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerStyle(.link)
                if showChecks {
                    ForEach(items, id: \.self) { Text("· " + $0).font(.ui(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                        .padding(.leading, 22)
                }
            }
        }
    }

    /// The second check's word on the site and the transaction: a quiet line when it has no concern, a warning that
    /// needs a tick when it has.
    @ViewBuilder private func secondCheck(_ jev: JevReview?, _ note: String?) -> some View {
        if let jev, jev.concern {
            ask("The second check has a concern", jev.text, toggle: "I understand the second check's warning", isOn: $acknowledgeJev)
        } else if let text = jev?.text ?? note {
            Label { Text("Second check: " + text) } icon: { Image(systemName: jev == nil ? "info.circle" : "checkmark.seal") }
                .font(.ui(12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What still needs the user's word: amber, with the one tick that lets Sign through.
    private func ask(_ title: String, _ detail: String, toggle: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: "exclamationmark.triangle.fill").font(.ui(13, .semibold)).foregroundStyle(Brand.jevInk)
            Text(detail).font(.ui(12)).foregroundStyle(Brand.jevInk.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            Toggle(toggle, isOn: isOn).font(.ui(12, .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.jevTint))
    }

    private func refused(_ problems: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Refused — it can't be signed", systemImage: "xmark.octagon.fill").font(.ui(13, .semibold))
            ForEach(problems, id: \.self) { Text("· " + $0).font(.ui(12)).fixedSize(horizontal: false, vertical: true) }
        }
        .foregroundStyle(Brand.blockedInk)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.blockedTint))
    }

    private func card(title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.ui(10, .semibold)).tracking(1).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.cardBorder))
    }

    private func line(_ text: String) -> some View { Text(text).fixedSize(horizontal: false, vertical: true) }
    private func note(_ text: String) -> some View { Text(text).font(.ui(10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }

    /// The domain without «www.», the part a phishing copy changes. A local page: its file's name, the path is the line below.
    private var host: String {
        let url = URL(string: request.origin), file = url?.lastPathComponent ?? ""
        let host = url?.host ?? (file.isEmpty ? request.origin : file)
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private func chip(_ text: String, _ symbol: String, ink: Color, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.ui(11, .semibold)).foregroundStyle(ink)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(tint))
            .fixedSize()
    }

    private func banner(_ text: String, _ symbol: String, ink: Color, tint: Color) -> some View {
        Label(text, systemImage: symbol).font(.ui(12, .semibold)).foregroundStyle(ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint))
    }

    /// What connecting gives the site, one row each.
    private func grants(_ rows: [(symbol: String, text: String)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { i in
                if i > 0 { Divider().padding(.leading, 44) }
                HStack(spacing: 12) {
                    Image(systemName: rows[i].symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary).frame(width: 20)
                    Text(rows[i].text).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.cardBorder))
    }

    private func pill(_ title: String, ink: Color, fill: Color) -> some View {
        Text(title).font(.ui(13, .semibold)).foregroundStyle(ink)
            .padding(.horizontal, 20).padding(.vertical, 9)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }

    private var heading: String {
        switch request.kind {
        case .connect, .connectEVM: "Connect site"
        case .message: "Sign text"
        case .typedData: "Sign data"
        case .evmTransaction: "Sign EVM transaction"
        case .transaction: "Sign transaction"
        }
    }

    private var approveTitle: String {
        if case .connect = request.kind { return "Connect" }
        if case .connectEVM = request.kind { return "Connect" }
        return "Sign"
    }

    private var canApprove: Bool {
        if case .lookalike = request.site, !trustLookalike { return false }
        if case .transaction(let r, _) = request.kind {
            return r.problems.isEmpty && (r.unknownPrograms.isEmpty || allowUnknown) && (r.jev?.concern != true || acknowledgeJev)
        }
        if case .evmTransaction(let r) = request.kind {
            return r.problems.isEmpty && (r.recipients.isEmpty || allowUnknown) && (r.jev?.concern != true || acknowledgeJev)
        }
        return true
    }
}

import CryptoKit
import EVMChain
import Foundation
import HyperliquidSigning
import SignerAPI
import SolanaChain
import TxGuard
import WalletCore

/// Everything that needs the seed happens here, after the guard. The app is not trusted with more than it
/// must supply: approved recipients (the user approved them in the app) and lookup-table contents (the signer
/// has no network). Token-account owners it claims are re-derived here, and with presence on, the system
/// prompt shows what the signer itself parsed, so a lying app is visible to the user.
enum Signer {
    /// Public addresses and the signer's settings, out of the seed's way so status never touches it: in the Keychain
    /// (SignerPrefs), not the sandbox's preferences file, which anything on the Mac could rewrite.
    static var defaults: SignerPrefs {
        #if DEBUG
        if let testPrefs { return testPrefs }
        #endif
        return .shared
    }

    #if DEBUG
    /// Tests only, Debug builds only: the settings one test task reads and writes, kept in memory (SignerPrefs(inMemory:)).
    @TaskLocal static var testPrefs: SignerPrefs?
    #endif

    /// The card a `.within` request was held to, and its line on every prompt while it signs: the bytes fit it.
    @TaskLocal static var card: String?
    /// The app's words, so only one line of them: no control characters (a token's symbol comes from its contract).
    static var cardLine: String {
        card.map { c in
            // Control and format characters (bidi, zero-width) and every kind of line break: U+2028 and U+2029 aren't controls.
            let words = String(c.unicodeScalars.filter { !CharacterSet.controlCharacters.union(.newlines).contains($0) && !"«»;".unicodeScalars.contains($0) }.prefix(120).map(Character.init))
            return "\nfits the card «\(words)»: nothing more leaves, to no one else"
        } ?? ""
    }

    /// Whom the Relay order `id` pays, for a session's scope: none when it is this wallet's own address on any network
    /// (a bridge to oneself is still one prompt with its approve). An order the signer doesn't hold yet names no one it
    /// can read: a key of its own that fits no session, so one handed in between this and the handler's own look
    /// (another connection) can't sign inside a session that never named its payee.
    static func relayPayee(_ id: Data) -> [String] {
        guard let payee = RelayOrders.order(id)?.recipient else { return ["order not checked " + UUID().uuidString] }
        let own = Set(["solana", "evm", "near"].compactMap { try? address($0) }.map(RecipientStore.key))
        return own.contains(RecipientStore.key(payee)) ? [] : [payee]
    }

    /// Every request runs with its recipients and coins as the Touch ID session's scope (`SeedStore.scope`).
    static func handle(_ request: SignerRequest) throws -> SignerReply {
        // Named, so the session a prompt of its own opens is its own to end (a request inside another keeps the outer name).
        try SeedStore.$request.withValue(SeedStore.request ?? UUID()) {
            // A prompt whose request then signed nothing (a second prompt turned down, a refusal after it) leaves no
            // session: one no signature had used has no scope yet, so the next request of any kind took it unasked.
            defer { SeedStore.endUnused() }
            guard let scope = try? moveScope(request) else { return try handleRequest(request) }
            return try SeedStore.$scope.withValue(scope) { try handleRequest(request) }
        }
    }

    /// What a signature moves, for binding the session: the addresses money may go to, the coins it touches (Solana mints
    /// this wallet has a token account for in the transaction, EVM contracts, Hyperliquid markets), each tied to its
    /// network. A site's text or typed data is a scope of its own, by what is signed: with none it was inside every
    /// open session (the empty set is in any), so a move's Touch ID also signed whatever a site asked next, unseen
    /// (the 2026-11-10 review). nil: a request that signs nothing of the kind (settings).
    static func moveScope(_ request: SignerRequest) throws -> Set<String>? {
        // Only what the signed bytes say, never the app's lists of recipients or accounts (which could name everything).
        func keys(_ list: [String], owner: String?) -> [String] { list.map(RecipientStore.key).filter { $0 != owner.map(RecipientStore.key) } }
        // The contract called is always in it, and a right's spender too. A borrow, a deposit, a withdrawal, a claim or a
        // Relay deposit names no payee: with nothing in its scope it was inside every open session, so one Touch ID signed
        // any of them at any contract next, unseen (the 2026-11-13 review). A right and the deposit into the pool it was
        // given to still share one prompt: the pool is in both.
        func evm(_ chainId: UInt64, to: String, value: UInt64, data: Data, owner: String) -> [String] {
            let call = EVMCall.decode(data), weth = UniswapV2.on(chainId)?.weth
            // A swap out to the network's coin is followed by the unwrap of what it bought, one move: that unwrap has a
            // key of its own, which a swap that buys the wrapped coin carries. Not the token's address: with it in a
            // swap's scope, a transfer or a right at whatever the calldata called «the token bought» rode the swap's prompt.
            if case .unwrap = call, to.lowercased() == weth, value == 0 { return ["unwrap"] }
            var named: [String] = switch call {
            case .approve(let s, _), .increaseAllowance(let s, _): [s]
            case .permit2Approve(let t, let s, _, _): [t, s]
            // The coin a multisig's move pays in, as in the move's own signature (signSafeMove): without it another
            // coin's move to the same payee went inside that session.
            case .multisigExec(let target, _, _, _): [target]
            default: []
            }
            // A Relay deposit's payee, by the order it names: without it a deposit for another order, paying another
            // address approved before, went inside the first one's session (the 2026-11-15 review's second look).
            if let id = EVMCall.relayDepositID(to: to, data: data) { named += relayPayee(id) }
            // A v4 swap out to the wrapped coin (a WETH pool) is followed by the same unwrap.
            let buysWrapped = switch call {
            case .swap(_, let terms?): terms.buys.lowercased() == weth
            case .v4Swap(let s): s.takeCurrency.lowercased() == weth
            default: false
            }
            let unwrap = buysWrapped && weth != nil ? ["unwrap"] : [String]()
            return keys(call.payees(to: to, value: value, chainId: chainId) + named + [to], owner: owner) + (value > 0 ? ["native"] : []) + unwrap
        }
        switch request {
        case .signSolana(let wire, _, _, _, _, let sponsor):
            // The message's own keys its instructions use: where money goes must be one of them (the guard), coins too.
            let owner = try address("solana"), m = try SolanaMessage.parse(transaction: wire)
            let used = Set(m.instructions.flatMap(\.accounts)).compactMap { $0 < m.staticKeys.count ? m.staticKeys[$0] : nil }
            // A Relay deposit's payee too, by the order it names (the id is in the instruction's data, not its accounts):
            // as on EVM, a deposit for another order paying another address approved before went inside the session.
            return Set((used + [sponsor].compactMap { $0 } + SolanaGuard.relayDepositIDs(m).flatMap(relayPayee)).filter { $0 != owner }.map { "sol:" + $0 })
        case .signEVMTransaction(let chainId, _, _, _, _, let to, let value, let data, _):
            return Set(evm(chainId, to: to, value: value, data: data, owner: try address("evm")).map { "evm:\(chainId):" + $0 })
        case .signEVMBatch(let chainId, _, _, _, _, let calls, _):
            let owner = try address("evm")
            return Set(calls.flatMap { evm(chainId, to: $0.to, value: 0, data: $0.data, owner: owner) }.map { "evm:\(chainId):" + $0 })
        case .signSafeMove(let chainId, let safe, let to, let value, let data, _, _):
            // The multisig too: without it a move out of another multisig, to an address and in a coin the first one's
            // prompt covered, signed inside that session (the 2026-11-15 review).
            // And a key only a multisig's move carries: with the address alone, a move «out of» a contract some open
            // session had called signed unasked and made that contract a multisig the signer knows (Multisigs).
            let safeKey = keys([safe], owner: nil)
            return Set((evm(chainId, to: to, value: value, data: data, owner: try address("evm")) + safeKey + safeKey.map { "multisig:" + $0 }).map { "evm:\(chainId):" + $0 })
        case .signHyperliquidL1(let action, _, _):
            // By market and by what is done there (HLGuard.scope): an order's prompt covers its stop, a cancel's doesn't cover an order.
            return HLGuard.scope(action)
        case .signHyperliquidUser(let action, _, _): return HLGuard.sendScope(action)
        case .signSponsoredTransfer(let chainId, _, _, let token, let to, _, _):
            return Set(keys([token, to], owner: nil).map { "evm:\(chainId):" + $0 })
        case .signRelayMulticallPermit(let chainId, let token, let value, let validBefore, let relayer, let refundTo, let nftRecipient, let metadata, let calls):
            // The order's payee too, as in a plain transfer's: without it a second permit paying another address, one
            // approved before, signed inside the first one's session (the 2026-11-15 review).
            let owner = try? address("evm")
            let m = RelayMulticallPermit(chainId: chainId, token: token, from: owner ?? "", value: value, validBefore: validBefore, relayer: relayer,
                                         refundTo: refundTo, nftRecipient: nftRecipient, metadata: metadata,
                                         calls: calls.map { .init(target: $0.target, allowFailure: $0.allowFailure, value: $0.value, callData: $0.data) })
            return Set(keys([token, relayer, refundTo] + (m.depositID.map(relayPayee) ?? []), owner: owner).map { "evm:\(chainId):" + $0 })
        case .signPersonal(let text), .signSolanaMessage(let text), .signTypedData(let text): return ["text:" + Keccak.hash256(text).hex]
        case .signNearTransfer(_, let receiver, _, _, _): return ["near:" + receiver]
        case .signNearIntentDeposit(_, let depositAddress, _, _): return ["near:" + depositAddress]
        case .signBitcoin(_, let to, _, _, _): return ["btc:" + to]
        // A scope of its own, by the transaction it replaces: the original's prompt never covers a higher fee for it.
        case .bumpBitcoin(let original, _, _): return ["btc:bump:" + ((try? BitcoinTransaction.parse(original).id) ?? original.hex)]
        default: return nil
        }
    }

    static func handleRequest(_ request: SignerRequest) throws -> SignerReply {
        switch request {
        case .status:
            var r = SignerReply(ok: true)
            let wallets = Wallets.all
            // remove() before 2026-11-01 could leave the automation wallet on, its addresses mirrored as «ours»: put them back.
            if defaults.string(forKey: "activeWallet") != Wallets.active?.id { Wallets.activate(Wallets.active) }
            r.hasWallet = !wallets.isEmpty
            r.wallets = wallets
            r.activeWallet = Wallets.active?.id
            r.solanaAddress = defaults.string(forKey: "solana")
            r.evmAddress = defaults.string(forKey: "evm")
            r.nearAddress = defaults.string(forKey: "near")
            r.bitcoinAddress = defaults.string(forKey: "bitcoin")
            r.bitcoinXpub = Wallets.active?.bitcoinXpub
            r.agentAddress = AgentStore.load().flatMap { try? EVMAccount.address(privateKey: $0) }
            r.agentActive = defaults.bool(forKey: agentActiveKey) && r.agentAddress != nil
            r.sessionLength = SeedStore.sessionLength
            r.limits = Limits.current
            r.codeSet = CodeStore.isSet
            return r

        case .setCode(let code):
            if let problem = Passcode.problem(code) { throw WalletError(problem) }
            // In person every time, even with no wallet yet: a code set silently would sign for every wallet sealed under
            // it later. A Debug signer that holds only the public test wallet (its self-test) is the one exception.
            #if DEBUG
            let onlyPublicTest = !Wallets.all.isEmpty && Wallets.all.allSatisfy { $0.solana == publicTestSolana }
            #else
            let onlyPublicTest = false
            #endif
            if !onlyPublicTest {
                try SeedStore.confirm("save your new 6-digit passcode: it opens the app" + (Presence.touchID ? "" : " and signs your moves"))
            }
            defer { SeedStore.endSession() } // a confirmation, not a move: it leaves no session for an unrelated signature
            try CodeStore.set(code, presence: SeedStore.confirmed)
            var r = SignerReply(ok: true)
            r.codeSet = true
            return r

        case .clearCode:
            if CodeStore.isSet {
                try SeedStore.confirm("turn off your passcode")
                SeedStore.endSession()
                CodeStore.clear()
            }
            var r = SignerReply(ok: true)
            r.codeSet = false
            return r

        case .enterCode(let code, let sign):
            guard CodeStore.isSet else {
                var r = SignerReply(ok: false, error: "There is no passcode: your Mac password opens ihatecrypto.")
                (r.codeSet, r.codeOff) = (false, true)
                return r
            }
            switch CodeStore.enter(code) {
            case .right(let context):
                if sign, CodeStore.signs { SeedStore.startCodeSession(context) }
                var r = SignerReply(ok: true)
                r.codeSet = true
                return r
            case .wrong(let left):
                var r = SignerReply(ok: false, error: "Wrong code · \(left) \(left == 1 ? "try" : "tries") left")
                r.codeSet = true
                return r
            case .uncounted:
                var r = SignerReply(ok: false, error: "The signer couldn't count this try, so it didn't check the code: try again.")
                r.codeSet = true
                return r
            case .off:
                var r = SignerReply(ok: false, error: "\(CodeStore.tries) wrong codes: the code is off. Only your Mac password opens ihatecrypto and signs now.")
                (r.codeSet, r.codeOff) = (false, true)
                return r
            }

        case .enableAgent:
            let owner = try address("evm")
            var agentKey = AgentStore.load()
            let made = agentKey == nil
            if made { agentKey = try AgentStore.make() }
            let agent = try EVMAccount.address(privateKey: agentKey!)
            guard agent.lowercased() != owner.lowercased() else { throw WalletError("The agent key matches the main key.") }
            let nonce = UInt64(Date().timeIntervalSince1970 * 1000)
            // In person every time: an open Touch ID session from another move doesn't turn the key on (the 2026-10-24 review).
            try confirmAfresh("approve a Hyperliquid trading key: buys up to $\(Limits.current.agentOrder) an order without \(Presence.name) for \(agentDaysText), it can't withdraw money")
            let (action, signature) = try withKey("evm", reason: "approve a trading key: orders without \(Presence.name), and it can't withdraw money") {
                try HLSigner.approveAgent(agent: agent, name: "ihatecrypto", nonce: nonce, privateKey: $0, mainnet: true)
            }
            // Kept only once its approval is signed: a Touch ID turned down leaves no key that Settings would call paused.
            if made { try AgentStore.save(agentKey!) }
            renewAgent(agentRenewedKey)
            SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
            var r = SignerReply(ok: true)
            r.agentAddress = agent
            r.action = action
            r.signature = signature
            r.nonce = nonce
            r.checks = ["Approving an agent key created inside the signer: it can trade but not withdraw."]
            return r

        case .setAgentActive(let on):
            // Resuming a paused trading key is the user's decision: it asks for Touch ID like a signature.
            // So does one whose week is over (agentWeek): the app can't keep it going by turning it on again.
            if on, !defaults.bool(forKey: agentActiveKey) || !agentFresh(agentRenewedKey), AgentStore.load() != nil {
                // A fresh prompt, not an open session's: SeedStore.confirm always asks.
                try confirmAfresh("turn the Hyperliquid trading key on for \(agentDaysText): buys up to $\(Limits.current.agentOrder) an order without \(Presence.name), it can't withdraw money")
                SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
                renewAgent(agentRenewedKey)
            }
            defaults.set(on && AgentStore.load() != nil, forKey: agentActiveKey)
            var r = SignerReply(ok: true)
            r.agentActive = defaults.bool(forKey: agentActiveKey)
            return r

        case .createWallet(let requirePresence):
            // Without Touch ID it can only be a test wallet: a phrase made here and now, never one imported with money on it.
            let phrase = Mnemonic.generate()
            try confirmInPerson(requirePresence ? "add a new wallet to ihatecrypto and sign with it"
                                                : "add a TEST wallet that signs WITHOUT \(Presence.name) — keep only a few dollars on it")
            var r = try store(phrase: phrase, passphrase: "", requirePresence: requirePresence, test: !requirePresence)
            r.phrase = phrase
            return r

        case .createAutomationWallet:
            // Next to a Touch ID wallet only, and one: it's a budget beside the real money, never the only key.
            guard !Wallets.all.isEmpty, !Wallets.all.contains(where: \.isAutomation) else {
                throw WalletError(Wallets.all.isEmpty ? "Add your main wallet first." : "There is an automation wallet already.")
            }
            try confirmInPerson("add an AUTOMATION wallet: scheduled tasks sign with it WITHOUT \(Presence.name) — keep only their budget on it")
            return try store(phrase: Mnemonic.generate(), passphrase: "", requirePresence: false, test: true, automation: true)

        case .within(let cap, let inner):
            // Refused before any prompt when the bytes go past the card.
            if let why = try pastCard(cap, inner) { return refused(why) }
            return try $card.withValue(cap.card) { try handle(inner) }

        case .asWallet(let id, let inner):
            guard let wallet = Wallets.all.first(where: { $0.id == id }), wallet.isAutomation else {
                throw WalletError("Only the automation wallet signs for a scheduled task.")
            }
            switch inner {
            case .signSolana, .signEVMTransaction, .signEVMBatch, .signHyperliquidL1, .signHyperliquidUser, .signRelayNonceMapping,
                 .signReceiveAuthorization, .signRelayMulticallPermit, .signSponsoredTransfer, .signNearIntentDeposit, .signNearTransfer,
                 .relayOrder, .within: break
            default: throw WalletError("The automation wallet signs only a task's moves.")
            }
            return try Wallets.$signing.withValue(wallet) {
                // Its dollars counted by the signer, against the person's day and week (Automation.spend).
                // Past the card: refused before its budget asks anyone.
                if case .within(let cap, let held) = inner, let why = try pastCard(cap, held) { return refused(why) }
                let dollars = try Automation.spend(inner)
                do {
                    let reply = try handle(inner)
                    if reply.ok { Automation.Allowances.signed(inner) } else { Limits.refund(.automation, dollars) }
                    return reply
                } catch {
                    Limits.refund(.automation, dollars)
                    throw error
                }
            }

        case .importMnemonic(let phrase, let passphrase, let requirePresence):
            _ = try Mnemonic.validate(phrase) // a mistyped phrase fails before any prompt
            try confirmInPerson("add a wallet from a recovery phrase to ihatecrypto and sign with it")
            return try store(phrase: phrase, passphrase: passphrase, requirePresence: requirePresence)

        case .addressBook:
            var r = SignerReply(ok: true)
            r.addresses = AddressBookStore.all()
            return r

        case .saveAddresses(let entries):
            guard !entries.isEmpty else { throw WalletError("Nothing to save.") }
            for e in entries {
                guard !e.name.trimmingCharacters(in: .whitespaces).isEmpty, let net = AddressCheck.Network(rawValue: e.network) else {
                    throw WalletError("An address needs a name and a network.")
                }
                if let problem = AddressCheck.problem(e.address, network: net) { throw WalletError(problem) }
                if let problem = AddressCheck.labelProblem(e.name) ?? AddressCheck.labelProblem(e.memo) { throw WalletError("\(e.address): \(problem)") }
            }
            // The whole address on the prompt, not its ends: a look-alike differs in the middle. It starts the line, before
            // the name, so no name can stand where an address should be.
            // A twin of an address already known goes on the prompt under it: saving it stays the user's call (E-5, variant B).
            let known = knownAddresses()
            let lines = entries.map { e in
                "\(e.address) on \(AddressCheck.Network(rawValue: e.network)?.title ?? e.network) as «\(e.name)»" + (e.memo.isEmpty ? "" : ", memo \(e.memo)")
                    + (AddressCheck.lookalike(e.address, among: known).map { "\n  looks like \($0.name): same start and end, a different middle" } ?? "")
            }
            try SeedStore.confirm("save to your address book (check every character):\n" + lines.joined(separator: "\n"))
            defer { SeedStore.endSession() } // a confirmation, not a move: it leaves no session for an unrelated signature
            var book = AddressBookStore.all()
            for e in entries {
                book.removeAll { $0.name.lowercased() == e.name.lowercased() && $0.network == e.network }
                book.append(e)
            }
            try AddressBookStore.save(book)
            var r = SignerReply(ok: true)
            r.addresses = book
            return r

        case .removeAddress(let name, let network):
            var book = AddressBookStore.all()
            book.removeAll { $0.name.lowercased() == name.lowercased() && $0.network == network }
            try AddressBookStore.save(book)
            var r = SignerReply(ok: true)
            r.addresses = book
            return r

        case .importPrivateKey(let text):
            let imported = try ImportedKey.parse(text) // a malformed key fails before any prompt
            let address = try imported.address()
            try confirmInPerson("add the \(imported.chain) key of \(address) to ihatecrypto and sign with it")
            return switch imported {
            case .solana(let secret): try add(secret: secret, kind: "solana", solana: address, evm: nil, near: nil, requirePresence: true)
            case .evm(let secret): try add(secret: secret, kind: "evm", solana: nil, evm: address, near: nil, requirePresence: true)
            }

        case .setActiveWallet(let id):
            guard let wallet = Wallets.all.first(where: { $0.id == id }) else { throw WalletError("No such wallet.") }
            // The automation wallet signs only a task's moves, through asWallet: on, it would sign any request directly.
            guard !wallet.isAutomation else { throw WalletError("The automation wallet signs only scheduled tasks' moves. It can't be the wallet that's on.") }
            // Which wallet signs, and whose addresses ihatecrypto shows for deposits, is the user's call in person.
            if wallet.id != Wallets.active?.id {
                try confirmInPerson("sign with the wallet «\(wallet.label)» from now on:\n\(addresses(wallet))")
                SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
            }
            Wallets.activate(wallet)
            var r = SignerReply(ok: true)
            r.wallets = Wallets.all
            r.activeWallet = wallet.id
            return r

        case .removeWallet(let id):
            guard let wallet = Wallets.all.first(where: { $0.id == id }) else { throw WalletError("No such wallet.") }
            try confirmInPerson("REMOVE the wallet «\(wallet.label)» from ihatecrypto: without its phrase or key its money can't be reached from here\n\(addresses(wallet))")
            remove(wallet)
            var r = SignerReply(ok: true)
            r.wallets = Wallets.all
            r.activeWallet = Wallets.active?.id
            return r

        case .renameWallet(let id, let label):
            let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 32 else { throw WalletError("A wallet's name is 1 to 32 characters.") }
            // No line breaks or invisible characters: a name shows on Touch ID prompts beside the addresses.
            if let problem = AddressCheck.labelProblem(name) { throw WalletError(problem) }
            var list = Wallets.all
            guard let i = list.firstIndex(where: { $0.id == id }) else { throw WalletError("No such wallet.") }
            // In person: the name heads the prompts that switch to a wallet and remove one, so a program that took the
            // app over could first give the main wallet's name to another (the 2026-11-13 review).
            if list[i].label != name {
                try confirmInPerson("rename the wallet «\(list[i].label)» to «\(name)»\n\(addresses(list[i]))")
                SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
            }
            list[i].label = name
            Wallets.save(list)
            var r = SignerReply(ok: true)
            r.wallets = list
            r.activeWallet = Wallets.active?.id
            return r

        case .nearAddress:
            var r = SignerReply(ok: true)
            if let known = defaults.string(forKey: "near") {
                r.nearAddress = known
            } else {
                // A phrase wallet imported before NEAR: derive once (one unlock), then keep it with the wallet.
                let near = try withKey("near", reason: "show your NEAR address, derived from your phrase") { try NearAccount.implicit(privateKey: $0) }
                defaults.set(near, forKey: "near")
                var list = Wallets.all
                if let i = list.firstIndex(where: { $0.id == Wallets.activeID }) { list[i].near = near; Wallets.save(list) }
                r.nearAddress = near
            }
            return r

        case .bitcoinAddress:
            var r = SignerReply(ok: true)
            if let known = defaults.string(forKey: "bitcoin"), let xpub = Wallets.active?.bitcoinXpub {
                (r.bitcoinAddress, r.bitcoinXpub) = (known, xpub)
            } else {
                // A phrase wallet added before Bitcoin, or before its receive addresses: derive once (one unlock), then
                // keep the address and the account's public key with the wallet.
                let (bitcoin, xpub) = try withBitcoinKeys([0], reason: "show your Bitcoin addresses, derived from your phrase") { keys, xpub in
                    (try BitcoinAccount.address(privateKey: keys[0]), xpub.hex)
                }
                defaults.set(bitcoin, forKey: "bitcoin")
                var list = Wallets.all
                if let i = list.firstIndex(where: { $0.id == Wallets.activeID }) { list[i].bitcoin = bitcoin; list[i].bitcoinXpub = xpub; Wallets.save(list) }
                (r.bitcoinAddress, r.bitcoinXpub) = (bitcoin, xpub)
            }
            return r

        case .ledgerAgent(let owner, let create):
            let id = try ledgerAgentID(owner)
            var key = AgentStore.load(id: id)
            if key == nil, create {
                key = try AgentStore.make()
                try AgentStore.save(key!, id: id)
            }
            var r = SignerReply(ok: true)
            r.agentAddress = key.flatMap { try? EVMAccount.address(privateKey: $0) }
            r.agentActive = r.agentAddress != nil && defaults.string(forKey: "agentActive-" + id) == "on"
            return r

        case .setLedgerAgentActive(let owner, let on):
            let id = try ledgerAgentID(owner)
            guard AgentStore.load(id: id) != nil else { throw WalletError("This Ledger has no trading key yet: approve one on the Ledger first.") }
            // Back on after a lock is the user's decision, as for a wallet's own key.
            // The first time too: that the Ledger approved this key is only the app's word (the 2026-11-08 review).
            let state = defaults.string(forKey: "agentActive-" + id)
            if on, state == nil || state == "paused" || state == "on" && !agentFresh("agentRenewed-" + id) {
                try SeedStore.confirm("turn the Hyperliquid trading key of your Ledger \(owner) on for \(agentDaysText): buys up to $\(Limits.current.agentOrder) an order without \(Presence.name)")
                renewAgent("agentRenewed-" + id)
                SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
            }
            defaults.set(on ? "on" : "paused", forKey: "agentActive-" + id)
            var r = SignerReply(ok: true)
            r.agentActive = on
            return r

        case .signLedgerAgentL1(let owner, let action, let nonce):
            let id = try ledgerAgentID(owner)
            guard HLSigner.isTrading(action) else {
                var v = Verdict()
                v.problems.append("The Ledger's trading key signs orders, cancels and leverage only. Anything else is signed on the Ledger.")
                return refused(v)
            }
            guard defaults.string(forKey: "agentActive-" + id) == "on", var agent = AgentStore.load(id: id) else {
                throw WalletError("The Ledger's trading key is off: approve it on the Ledger, or turn it back on.")
            }
            guard agentFresh("agentRenewed-" + id) || HLAction.onlyReduces(action) else {
                SeedStore.wipe(&agent)
                throw WalletError("The Ledger's trading key opens positions for \(agentDaysText) after \(Presence.name) and those are over, stops and closes still go. "
                                  + "Turn it off and on in Settings › Wallet › Hyperliquid to go on.")
            }
            defer { SeedStore.wipe(&agent) }
            let verdict = HLGuard.check(action, owner: owner, recipients: [])
            guard verdict.ok else { return refused(verdict) }
            // Within the person's limits only: there's no key here to sign the rest in person, so the Ledger signs it.
            let opening = HLAction.opening(action)
            if let why = try pastLeverage(action) ?? agentTake(opening) {
                var v = Verdict()
                v.problems.append("The Ledger's trading key: \(why). \(ledgerDevice)")
                return refused(v)
            }
            var r = SignerReply(ok: true)
            do { r.signature = try HLSigner.signL1(action, privateKey: agent, nonce: nonce, mainnet: true) }
            catch { if case .dollars(let d) = opening { Limits.refund(.agent, d) }; throw error }
            r.checks = verdict.checks
            return r

        case .lock:
            SeedStore.endSession()
            defaults.set(false, forKey: agentActiveKey)
            // A Ledger's trading keys pause too: turning one back on asks for Touch ID.
            for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("agentActive-ledger-") && value as? String == "on" {
                defaults.set("paused", forKey: key)
            }
            var r = SignerReply(ok: true)
            r.agentActive = false
            r.checks = ["The \(Presence.short) session ended. The trading key is paused."]
            return r

        case .setSessionLength(let seconds):
            guard SignerSession.choices.contains(seconds) else { throw WalletError("A confirmation can stay valid for 1, 5, 15 or 30 minutes.") }
            if seconds > SeedStore.sessionLength {
                try SeedStore.confirm("skip \(Presence.name) for \(seconds / 60) min after each confirmation")
            }
            defaults.set(seconds, forKey: "sessionLength")
            SeedStore.endSession()
            var r = SignerReply(ok: true)
            r.sessionLength = seconds
            return r

        case .setLimits(var limits):
            let was = Limits.current
            // A sender that doesn't know the trading rules (an older app) leaves them as they are.
            if limits.trading == nil { limits.trading = was.trading }
            if let problem = limits.problem { throw WalletError(problem) }
            let looser = limits.looser(than: was)
            // The trading rules ask on any change, lowered too (the owner, 2026-11-12): only the person sets them.
            let rules = limits.trading?.changes(from: was.trading) ?? []
            // In person even with no wallet yet: limits set silently then would hold for every wallet added later.
            if !looser.isEmpty || !rules.isEmpty, !holdsPublicTestWallet {
                try SeedStore.confirm(((looser.isEmpty ? [] : ["loosen your limits:"] + looser)
                                       + (rules.isEmpty ? [] : ["change your trading rules:"] + rules)).joined(separator: "\n"))
                SeedStore.endSession() // a confirmation, not a move: it leaves no session for an unrelated signature
            }
            // Another change saved while the prompt was up: this one was asked against limits no longer in force.
            guard Limits.current == was else { throw WalletError("The limits changed while you were asked: nothing was saved. Look at them again.") }
            Limits.save(limits)
            var r = SignerReply(ok: true)
            r.limits = Limits.current
            return r

        case .endSession:
            SeedStore.endSession()
            return SignerReply(ok: true)

        case .signNearIntentDeposit(let amount, let depositAddress, let nonce, let blockHash):
            guard let yocto = UInt128(amount), yocto > 0 else { throw WalletError("Not a NEAR amount: \(amount).") }
            guard AddressCheck.isNEARImplicit(depositAddress) else { throw WalletError("Not a 1Click deposit account: \(depositAddress).") }
            guard blockHash.count == 32 else { throw WalletError("A NEAR block hash is 32 bytes.") }
            let doing = "sell \(NearTransaction.near(yocto)) NEAR: wrapped and sent to the 1Click deposit \(depositAddress.prefix(8))…\(depositAddress.suffix(6))"
            try approve([depositAddress], doing: doing)
            var r = SignerReply(ok: true)
            r.signedRaw = try withNearKey(reason: doing) { nearSecret, account in
                try NearTransaction.sign(receiver: NearTransaction.wrapContract, nonce: nonce, blockHash: blockHash,
                                         actions: NearTransaction.intentDeposit(account: account, depositAddress: depositAddress, amount: yocto),
                                         privateKey: nearSecret).signed
            }
            r.checks = ["\(NearTransaction.near(yocto)) NEAR → wNEAR → \(depositAddress) (1Click)"]
            return r

        case .signNearTransfer(let amount, let receiver, let recipients, let nonce, let blockHash):
            guard let yocto = UInt128(amount), yocto > 0 else { throw WalletError("Not a NEAR amount: \(amount).") }
            try checkNearRecipient(receiver, recipients, blockHash)
            try approve([receiver], doing: "send \(NearTransaction.near(yocto)) NEAR to \(receiver)")
            var r = SignerReply(ok: true)
            r.signedRaw = try withNearKey(reason: "send \(NearTransaction.near(yocto)) NEAR to \(receiver)") { nearSecret, account in
                guard receiver != account else { throw WalletError("That is this wallet's own NEAR account.") }
                return try NearTransaction.sign(receiver: receiver, nonce: nonce, blockHash: blockHash, actions: [.transfer(deposit: yocto)], privateKey: nearSecret).signed
            }
            r.checks = ["\(NearTransaction.near(yocto)) NEAR → \(receiver)"]
            return r

        case .signBitcoin(let coins, let to, let amount, let feeRate, let recipients):
            guard AddressCheck.problem(to, network: .bitcoin) == nil, let pays = BitcoinAccount.script(paying: to) else {
                throw WalletError("Not a Bitcoin address: \(to).")
            }
            guard recipients.contains(to) else { throw WalletError("\(to) isn't a saved address: bitcoin goes only to one.") }
            let own = try address("bitcoin")
            guard let ownScript = BitcoinAccount.script(paying: own) else { throw WalletError("This wallet's Bitcoin address isn't one.") }
            let owners = try bitcoinOwners(coins, own: ownScript)
            guard pays != ownScript, !owners.contains(pays) else { throw WalletError("That is one of this wallet's own Bitcoin addresses.") }
            // Each coin read from the transaction that made it: its id worked out here, its value and script from its bytes.
            let spent = try BitcoinSpend.read(zip(coins, owners).map { ($0.transaction, $0.index, $1) })
            let plan = try BitcoinSpend.plan(coins: spent, to: pays, amount: amount, change: ownScript, feeRate: feeRate)
            // Never more to the network than to the recipient: a fee that big is a mistake, whatever the prompt says.
            guard plan.fee < plan.sent else {
                throw WalletError("The network fee of \(BitcoinAccount.btc(plan.fee)) BTC would be more than the \(BitcoinAccount.btc(plan.sent)) BTC sent: nothing was signed.")
            }
            let doing = "send \(BitcoinAccount.btc(plan.sent)) BTC to \(to), network fee \(BitcoinAccount.btc(plan.fee)) BTC (\(feeRate) sat/vB)"
                + (plan.change > 0 ? ", \(BitcoinAccount.btc(plan.change)) BTC back to this wallet" : "")
            try approve([to], doing: doing)
            var r = SignerReply(ok: true)
            r.signedRaw = try signBitcoinInputs(plan.transaction, coins: coins, owners: owners, values: plan.values, reason: doing)
            r.checks = ["\(BitcoinAccount.btc(plan.sent)) BTC → \(to), fee \(plan.fee) sat (\(feeRate) sat/vB)"
                        + (plan.change > 0 ? ", \(BitcoinAccount.btc(plan.change)) BTC back" : "")]
            return r

        case .bumpBitcoin(let original, let coins, let feeRate):
            let own = try address("bitcoin")
            guard let ownScript = BitcoinAccount.script(paying: own) else { throw WalletError("This wallet's Bitcoin address isn't one.") }
            let old = try BitcoinTransaction.parse(original)
            let owners = try bitcoinOwners(coins, own: ownScript)
            let spent = try BitcoinSpend.read(zip(coins, owners).map { ($0.transaction, $0.index, $1) })
            let bump = try BitcoinSpend.bump(old, spent: spent, owners: owners, change: ownScript, feeRate: feeRate)
            let sent = bump.transaction.outputs.filter { $0.script != ownScript }.reduce(UInt64(0)) { $0 + $1.value }
            guard bump.fee < sent else {
                throw WalletError("The network fee of \(BitcoinAccount.btc(bump.fee)) BTC would be more than the \(BitcoinAccount.btc(sent)) BTC sent: nothing was signed.")
            }
            let doing = "speed up your Bitcoin send of \(BitcoinAccount.btc(sent)) BTC: network fee \(BitcoinAccount.btc(bump.oldFee)) → \(BitcoinAccount.btc(bump.fee)) BTC (\(feeRate) sat/vB), the same recipients"
            // Always in person: it spends more of the wallet's bitcoin on the fee than the send's own prompt said.
            try confirmAfresh(doing)
            var r = SignerReply(ok: true)
            r.signedRaw = try signBitcoinInputs(bump.transaction, coins: coins, owners: owners, values: spent.map(\.value), reason: doing)
            r.checks = ["replaces \(old.id): fee \(bump.oldFee) → \(bump.fee) sat (\(feeRate) sat/vB), outputs to others unchanged"]
            return r

        case .signAgentMessage(let payload):
            let m = try AgentOwner.message(payload)
            try confirmAfresh(m.doing)
            var r = SignerReply(ok: true)
            r.signedRaw = try withNearKey(reason: m.doing) { secret, _ in
                try NearOwnerSigning.nep413(message: m.message, nonce: m.nonce, recipient: m.recipient, privateKey: secret)
            }
            r.checks = ["NEP-413 to \(m.recipient): \(m.doing)"]
            return r

        case .signAgentDelegate(let payload, let nonce, let maxBlockHeight, let policy):
            let d = try AgentOwner.delegate(payload)
            try AgentOwner.rulesShown(d.actions, policy: policy)
            // The rules in words from the signer's own reading: only addresses it knows, the owner being this wallet.
            let rules = try policy.map { json in
                let owner = try address("near")
                let known = RecipientStore.all().union(AddressBookStore.all().map(\.address))
                return try AgentOwner.policy(json, owner: owner, own: OwnStore.all(), known: known)
            }
            let doing = AgentOwner.prompt(d, rules: rules)
            try confirmAfresh(doing)
            var r = SignerReply(ok: true)
            r.signedRaw = try withNearKey(reason: doing) { secret, _ in
                try NearOwnerSigning.signDelegate(receiver: d.receiver, actions: d.actions, nonce: nonce, maxBlockHeight: maxBlockHeight, privateKey: secret)
            }
            r.checks = ["NEP-366 to \(d.receiver): \(d.doing)"]
            return r

        case .signNearDeleteAccount(let beneficiary, let recipients, let nonce, let blockHash):
            try checkNearRecipient(beneficiary, recipients, blockHash)
            try approve([beneficiary], doing: "delete your NEAR account into \(beneficiary)")
            // Always a fresh prompt, whatever Touch ID session is open: this empties and removes the account.
            try SeedStore.confirm("DELETE your NEAR account and send all the NEAR on it to \(beneficiary)")
            let (raw, account) = try withNearKey(reason: "delete your NEAR account into \(beneficiary)") { nearSecret, account in
                guard beneficiary != account else { throw WalletError("An account can't be deleted into itself.") }
                return (try NearTransaction.sign(receiver: account, nonce: nonce, blockHash: blockHash,
                                                 actions: [.deleteAccount(beneficiary: beneficiary)], privateKey: nearSecret).signed, account)
            }
            var r = SignerReply(ok: true)
            r.signedRaw = raw
            r.checks = ["NEAR account \(account.prefix(8))… deleted into \(beneficiary)"]
            return r

        case .forget:
            guard let wallet = Wallets.active else { return SignerReply(ok: true) }
            // Its addresses on the prompt, not only its name: the app can rename a wallet without asking (the 2026-11-08 review).
            try confirmInPerson("remove the wallet «\(wallet.label)» from ihatecrypto\n\(addresses(wallet))")
            remove(wallet)
            return SignerReply(ok: true)

        case .signSolanaMessage(let message):
            // A «message» that parses as a transaction would be a signed transaction once returned.
            guard (try? SolanaMessage.parse(message: message)) == nil, let text = String(data: message, encoding: .utf8),
                  !text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\n" && $0 != "\r" && $0 != "\t" }) else {
                var v = Verdict()
                v.problems.append("This isn't text but data that looks like a transaction: message signing refused.")
                return refused(v)
            }
            var r = SignerReply(ok: true)
            r.signatureBytes = try withKey("solana", reason: PersonalMessage.prompt(text)) {
                try Curve25519.Signing.PrivateKey(rawRepresentation: $0).signature(for: message)
            }
            r.checks = ["Only text was signed, not a transaction."]
            return r

        case .signPersonal(let message):
            guard !PersonalMessage.isBlindHash(message), message.count != 32 else {
                var v = Verdict()
                v.problems.append("The site asks to sign a hash, not text: such a signature could authorize anything.")
                return refused(v)
            }
            let text = String(data: message, encoding: .utf8) ?? "\(message.count) bytes"
            var r = SignerReply(ok: true)
            r.signature = try withKey("evm", reason: PersonalMessage.prompt(text)) {
                try EVMSigner.sign(digest: PersonalMessage.digest(message), privateKey: $0)
            }
            r.checks = ["Text was signed, not a transaction or an approval."]
            return r

        case .signTypedData(let json):
            let typed = try TypedData.parse(json)
            if let refusal = typed.refusal(owner: try address("evm")) {
                var v = Verdict()
                v.problems.append(refusal)
                return refused(v)
            }
            var r = SignerReply(ok: true)
            r.signature = try withKey("evm", reason: typed.prompt) { try EVMSigner.sign(digest: typed.digest, privateKey: $0) }
            r.checks = ["Signed \(typed.shownType) data for «\(typed.shownDomain)». The hash was computed by the signer."]
            return r

        case .signEVMTransaction(let chainId, let nonce, let maxPriorityFee, let maxFee, let gasLimit, let to, let value, let data, let recipients):
            let owner = try address("evm")
            var v = Verdict()
            let call = EVMCall.decode(data)
            let approved = Set(recipients.map { $0.lowercased() } + [owner.lowercased()])
            let tx = EVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFeePerGas: maxPriorityFee, maxFeePerGas: maxFee,
                                    gasLimit: gasLimit, to: to, value: value, data: data)
            if !EVMRPC.signable.contains(chainId) { v.problems.append("ihatecrypto doesn't sign for network \(chainId).") }
            // «0x» and 40 hex digits only: the checks below compare `to` as text (Data(evmAddress:)).
            if Data(evmAddress: to) == nil { v.problems.append("Not an address: \(to).") }
            if let refusal = call.refusal(sender: owner, chainId: chainId) { v.problems.append(refusal) }
            if let refusal = EVMCall.targetRefusal(to: to, data: data, sender: owner) { v.problems.append(refusal) }
            if let refusal = Batch7702.selfCall(to: to, data: data, owner: owner) { v.problems.append(refusal) }
            let deposit = EVMCall.relayDepositID(to: to, data: data), relayOrder = deposit.flatMap(RelayOrders.order)
            if deposit != nil, relayOrder == nil { v.problems.append(RelayOrders.unchecked) }
            if let relayOrder, let why = EVMCall.relayDepositProblem(to: to, value: value, data: data, order: relayOrder) { v.problems.append(why) }
            if let fee = tx.feeProblem { v.problems.append(fee) }
            // Coins (calldata or not), tokens, NFTs and spending rights go only to this wallet or an address approved in person.
            for payee in call.payees(to: to, value: value, chainId: chainId) where !approved.contains(payee.lowercased()) {
                v.problems.append("Money or the right to spend it goes to an unapproved address \(payee).")
            }
            guard v.ok else { return refused(v) }
            // A contract whose call can't be read is asked about in person once, whether or not the app named it: it's
            // allowed as a call, apart from money recipients (a site's contract comes as a recipient only to be asked about).
            // A page's call to one of Relay's proxies comes named among the recipients (the browser's): asked about as a call.
            // Safe's execTransaction is a multisig's move only at a multisig this signer signed a move of (Multisigs).
            let site = recipients.contains { RecipientStore.key($0) == to.lowercased() }, multisig = Multisigs.known(chainId, to)
            let doing = call.summary(chainId: chainId, to: to, value: value, site: site, multisig: multisig)
                + RelayOrders.line(relayOrder.map { [$0] } ?? []) + "\nnetwork fee " + tx.feeText
            // Asked about as money recipients: the addresses this call pays, as the signer read them from it, not the
            // app's list (every one it sent along was asked about, and one it spelled another way would have been skipped).
            // An unread contract is asked about as a call, not kept as a recipient for the coins sent along (EVMCall.asked).
            let asked = call.asked(to: to, value: value, chainId: chainId, site: site, multisig: multisig)
            let target = asked.call, paid = Set(asked.paid.map(RecipientStore.key))
            try approve(Array(paid) + (relayOrder.map { [$0.recipient] } ?? []), doing: doing)
            if let target { try approve([target], calls: true, doing: doing) }
            // A swap a person signs gets a prompt of its own, whatever session is open, as on Solana: with none, any
            // open session signed a swap of the whole balance at any rate, unseen (the 2026-11-13 review). The automation
            // wallet's is held to what its approval counted (Automation.spend).
            if call.swaps, Wallets.signing == nil { try confirmAfresh(doing) }
            var r = SignerReply(ok: true)
            r.signedRaw = try withKey("evm", reason: doing) {
                try tx.signed(privateKey: $0).raw
            }
            r.checks = ["Calldata parsed by the signer: no unlimited approvals, no spending by others, money only to approved addresses."]
            return r

        case .signSafeMove(let chainId, let safe, let to, let value, let data, let nonce, let recipients):
            let owner = try address("evm")
            let move = Safe.Move(chainId: chainId, safe: safe, to: to, value: value, data: data, nonce: nonce)
            var v = Verdict()
            if let why = Safe.refusal(move, approved: Set((recipients + [owner, safe]).map { $0.lowercased() })) { v.problems.append(why) }
            guard v.ok else { return refused(v) }
            // The addresses the move pays, as read from it; the multisig itself is no new address for its own move.
            let paid = Set(EVMCall.decode(data).payees(to: to, value: value, chainId: chainId).map(RecipientStore.key)).subtracting([RecipientStore.key(safe)])
            try approve(Array(paid), doing: "approve the multisig's move: " + move.summary)
            var r = SignerReply(ok: true)
            r.signature = try withKey("evm", reason: "approve the multisig's move: " + move.summary) {
                try EVMSigner.sign(digest: try move.hash(), privateKey: $0)
            }
            Multisigs.add(chainId, safe)
            r.checks = ["Multisig move hashed by the signer: a plain payment, money only to approved addresses."]
            return r

        case .signEVMBatch(let chainId, let nonce, let maxPriorityFee, let maxFee, let gasLimit, let signerCalls, let recipients):
            let owner = try address("evm")
            let calls = signerCalls.map { Batch7702.Call(to: $0.to, data: $0.data) }
            var v = Verdict()
            v.problems = Batch7702.problems(calls, owner: owner, chainId: chainId)
            if !EVMRPC.signable.contains(chainId) { v.problems.append("ihatecrypto doesn't sign for network \(chainId).") }
            let fee = EVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFeePerGas: maxPriorityFee, maxFeePerGas: maxFee,
                                     gasLimit: gasLimit, to: owner, value: 0, data: Data())
            if let problem = fee.feeProblem { v.problems.append(problem) }
            let approved = Set(recipients.map { $0.lowercased() } + [owner.lowercased()])
            var relayOrders: [RelayOrder] = []
            for c in calls {
                for payee in EVMCall.decode(c.data).payees(to: c.to, value: 0, chainId: chainId) where !approved.contains(payee.lowercased()) {
                    v.problems.append("Money or the right to spend it goes to an unapproved address \(payee).")
                }
                if let id = EVMCall.relayDepositID(to: c.to, data: c.data) {
                    if let order = RelayOrders.order(id) {
                        relayOrders.append(order)
                        if let why = EVMCall.relayDepositProblem(to: c.to, value: 0, data: c.data, order: order) { v.problems.append(why) }
                    } else { v.problems.append(RelayOrders.unchecked) }
                }
            }
            guard v.ok else { return refused(v) }
            // The prompt names every call, read from its calldata here, then that they go as one — and that the wallet
            // keeps running the batch account's code on that network afterwards (it accepts coins and tokens as before).
            let named = Set(recipients.map(RecipientStore.key))
            let lines = calls.map {
                EVMCall.decode($0.data).summary(chainId: chainId, to: $0.to, value: 0, site: named.contains($0.to.lowercased()), multisig: Multisigs.known(chainId, $0.to))
            }
            let net = EVMRPC.names[chainId] ?? "network \(chainId)"
            let doing = lines.joined(separator: "\nthen ") + RelayOrders.line(relayOrders)
                + "\nas one transaction: this wallet runs the audited batch account on \(net) (EIP-7702)\nnetwork fee " + fee.feeText
            // Each unread contract is asked about as in a single call, every time a person signs; one another call lets
            // spend (an exact approve for the chat's `call`) is a money recipient too, asked about as one the first time.
            let targets = calls.compactMap {
                EVMCall.decode($0.data).unreadTarget(to: $0.to, chainId: chainId, site: named.contains($0.to.lowercased()), multisig: Multisigs.known(chainId, $0.to))
            }
            let payees = Set(calls.flatMap { EVMCall.decode($0.data).payees(to: $0.to, value: 0, chainId: chainId) }.map(RecipientStore.key))
            try approve(Array(payees) + relayOrders.map(\.recipient), doing: doing)
            if !targets.isEmpty { try approve(targets, calls: true, doing: doing) }
            // A batch with a swap in it asks afresh like the swap alone.
            if calls.contains(where: { EVMCall.decode($0.data).swaps }), Wallets.signing == nil { try confirmAfresh(doing) }
            var r = SignerReply(ok: true)
            r.signedRaw = try withKey("evm", reason: doing) {
                try Batch7702.signed(chainId: chainId, nonce: nonce, maxPriorityFee: maxPriorityFee, maxFee: maxFee, gasLimit: gasLimit,
                                     owner: owner, calls: calls, privateKey: $0).raw
            }
            r.checks = ["Each call parsed by the signer and held to the one-call rules. The wallet runs only the audited batch account's code."]
            return r

        case .signSolana(let wire, let accounts, let recipients, let tokenOwners, let extraPrograms, let sponsor):
            let owner = try address("solana")
            let sponsorKey = try sponsor.map { s -> Data in
                guard let key = try? Base58.decode(s), key.count == 32 else { throw WalletError("The fee payer isn't a Solana address.") }
                return key
            }
            let message = try SolanaMessage.parse(transaction: wire)
            // Lookup tables are resolved by the app; the static part must be exactly what is in the transaction,
            // and money may not go to an account named only by a lookup table (no network here to check one).
            guard accounts.count >= message.staticKeys.count, Array(accounts.prefix(message.staticKeys.count)) == message.staticKeys else {
                throw WalletError("The account list doesn't match the transaction.")
            }
            var programs = SolanaGuard.knownPrograms
            for p in extraPrograms where programs[p] == nil { programs[p] = "program \(p.prefix(6))… (approved by you)" }
            let owners = verifiedOwners(tokenOwners, mints: accounts)
            var verdict = SolanaGuard.check(message, accounts: accounts,
                                            policy: SolanaPolicy(owner: owner, recipients: Set(recipients), programs: programs, trustLookupTables: false,
                                                                 sponsor: sponsor, maxSlippageBps: Limits.current.slippageBps),
                                            tokenOwners: owners)
            guard verdict.ok else { return refused(verdict) }
            let relayOrders = try SolanaGuard.relayDepositIDs(message).map { try RelayOrders.require($0) }
            // Each Relay deposit is its order's own coin and amount, as on EVM: the prompt names what the order pays, so a
            // deposit of more, or of another coin, went unseen (the 2026-11-13 review).
            let deposits = relayDeposits(message, accounts, owner: owner)
            verdict.problems += [deposits.problem.map { "A Relay deposit can't be signed: \($0)" }].compactMap { $0 }
                + deposits.read.compactMap { $0.order.inputProblem(coin: $0.coin, units: $0.units) }
            guard verdict.ok else { return refused(verdict) }
            // The programs the user allowed for this one transaction are named in full: they run with the wallet's authority.
            let extra = extraPrograms.filter { SolanaGuard.knownPrograms[$0] == nil && (try? Base58.decode($0))?.count == 32 }
                .map { "runs \($0), not on ihatecrypto's list" }
            let payer = sponsor.map { ["the network fee is paid by \($0.prefix(4))…\($0.suffix(4)), not by you"] } ?? []
            let doing = ([prompt("sign a Solana transaction", verdict)] + extra + payer).joined(separator: "\n") + RelayOrders.line(relayOrders)
            // The fee payer may get rent back from this wallet: then it's a payee like any other, allowed in person once. One that
            // gets nothing of the wallet's (a JupiterZ maker, which only swaps) isn't kept as an address money may go to.
            let payee = sponsor.flatMap { SolanaGuard.refundsSponsor(message, accounts: accounts, owner: owner, sponsor: $0) ? [$0] : nil } ?? []
            // Asked about: only the addresses this transaction pays (an account of its own, or the proven owner of one),
            // not every one the app sent along with it (the 2026-11-13 review).
            let paid = Set(message.staticKeys).union(message.staticKeys.compactMap { owners[$0] })
            try approve(recipients.filter(paid.contains) + payee + relayOrders.map(\.recipient), doing: doing)
            // A program not on the list runs with this wallet's authority and the signer can't read what it does: every
            // such transaction asks in person afresh, whatever session is open (the 2026-10-24 review).
            if !extra.isEmpty { try confirmAfresh(doing + "\nit can move anything in this wallet: sign only if you trust this site") }
            // A swap a person signs gets a prompt of its own, whatever session is open: its rate is theirs to judge (the
            // automation wallet's swaps are held to its dollars instead). Past the person's limits (slippage, a site's
            // fee): in person afresh, even for the automation wallet.
            if !verdict.askAfresh.isEmpty || verdict.swaps && Wallets.signing == nil {
                try confirmAfresh(([doing] + verdict.askAfresh).joined(separator: "\n"))
            }
            var r = SignerReply(ok: true)
            r.signedWire = try withKey("solana", reason: doing) {
                try SolanaTransaction.sign(wire, privateKey: $0, sponsor: sponsorKey).wire
            }
            r.checks = verdict.checks
            return r

        case .signReceiveAuthorization:
            // Relay's v3 proxy alone: nothing this signature covers names the order, so whom Relay pays would be only its
            // quote's word. Off (the owner, 2026-10-24); v3.2's pair (signRelayMulticallPermit) binds the order and signs.
            var v = Verdict()
            v.problems.append("A payment by signature that names no Relay order: whom it pays can't be checked, so ihatecrypto doesn't sign it.")
            return refused(v)

        case .signX402(let chainId, let token, let to, let value, let validBefore, let nonce, let service):
            let owner = try address("evm")
            let a = X402Authorization(chainId: chainId, token: token, from: owner, to: to, value: value, validBefore: validBefore, nonce: nonce)
            if let refusal = a.refusal(owner: owner, now: UInt64(Date().timeIntervalSince1970)) {
                var v = Verdict()
                v.problems.append(refusal)
                return refused(v)
            }
            // Each payment confirmed in person with its amount and payee; the payee isn't saved as a recipient, so it
            // can't receive anything else later without its own prompt.
            let name = String(service.unicodeScalars.filter { !CharacterSet.controlCharacters.union(.newlines).contains($0) }.prefix(60).map(Character.init))
            let doing = a.summary + " · \(name)"
            try confirmAfresh(doing)
            let digest = try a.typed().parts().digest
            var r = SignerReply(ok: true)
            r.signatures = try withKey("evm", reason: doing) { key in [try EVMSigner.sign(digest: digest, privateKey: key)] }
            r.checks = ["The signer built the x402 authorization itself: a dollar it knows, from this wallet, at most $5, valid an hour."]
            return r

        case .signSponsoredTransfer(let chainId, let nonce, let gasLimit, let token, let to, let amount, let recipients):
            let owner = try address("evm")
            let t = SponsoredTransfer(chainId: chainId, nonce: nonce, gasLimit: gasLimit, token: token, to: to, amount: amount)
            var v = Verdict()
            if let refusal = t.refusal { v.problems.append(refusal) }
            let approved = Set(recipients.map(RecipientStore.key) + [RecipientStore.key(owner)])
            if !approved.contains(RecipientStore.key(to)) { v.problems.append("Money goes to an unapproved address \(to).") }
            guard v.ok else { return refused(v) }
            try approve(recipients.filter { RecipientStore.key($0) == RecipientStore.key(to) && RecipientStore.key($0) != RecipientStore.key(owner) },
                        doing: t.summary)
            var r = SignerReply(ok: true)
            r.signedRaw = try withKey("evm", reason: t.summary) { try t.signed(privateKey: $0).raw }
            r.checks = ["The signer built the transfer itself: a dollar it knows, to an approved address, gas price zero."]
            return r

        case .signRelayMulticallPermit(let chainId, let token, let value, let validBefore, let relayer, let refundTo, let nftRecipient, let metadata, let calls):
            let owner = try address("evm")
            let m = RelayMulticallPermit(chainId: chainId, token: token, from: owner, value: value, validBefore: validBefore, relayer: relayer,
                                         refundTo: refundTo, nftRecipient: nftRecipient, metadata: metadata,
                                         calls: calls.map { .init(target: $0.target, allowFailure: $0.allowFailure, value: $0.value, callData: $0.data) })
            guard let id = m.depositID else { throw WalletError(RelayOrders.unchecked) }
            let order = try RelayOrders.require(id)
            if let refusal = m.refusal(owner: owner, now: UInt64(Date().timeIntervalSince1970)) {
                var v = Verdict()
                v.problems.append(refusal)
                return refused(v)
            }
            // The dollars it gives Relay are the order's own: more, or another coin, would stay in the depository while the
            // prompt named only what the order pays (the 2026-11-13 review).
            if let why = order.inputProblem(coin: token.lowercased(), units: Decimal(value)) {
                var v = Verdict()
                v.problems.append(why)
                return refused(v)
            }
            // After the checks: a request that is refused leaves no address among the approved ones (the 2026-11-13 review).
            try approve([order.recipient], doing: order.summary)
            let permit = try m.permit()
            let digests = [try m.digest(), try permit.typed().parts().digest]
            var r = SignerReply(ok: true)
            r.signatures = try withKey("evm", reason: permit.summary + "\ninto Relay's depository for this wallet" + RelayOrders.line([order])) { key in
                try digests.map { try EVMSigner.sign(digest: $0, privateKey: key) }
            }
            r.checks = ["The signer read Relay's calls itself (one deposit into its depository for this wallet) and computed the nonce they bind."]
            return r

        case .signHyperliquidL1(let action, let nonce, let mainnet):
            let verdict = HLGuard.check(action, owner: try address("evm"), recipients: [])
            guard verdict.ok else { return refused(verdict) }
            // Orders, cancels and leverage go through the agent when it is active: it cannot move money out,
            // so no Touch ID. Otherwise the main key signs.
            // The agent signs trading only; anything that moves money (a vault transfer) takes the main key.
            // Past its week the agent still cancels and places reduce-only orders (stops, takes, closes), so a position
            // stays protected; what opens or adds to one takes the main key in person, and that renews the week.
            var r = SignerReply(ok: true)
            let agentOn = HLSigner.isTrading(action) && defaults.bool(forKey: agentActiveKey)
            let fresh = agentFresh(agentRenewedKey) || HLAction.onlyReduces(action)
            // Within the person's limits (Settings): an opening buy up to its price × size, under one order's and the day's
            // dollars. An opening sell or TWAP, or more, takes the main key in person (the 2026-11-08 review).
            let opening = HLAction.opening(action)
            var agent = agentOn && fresh ? AgentStore.load() : nil
            defer { if agent != nil { SeedStore.wipe(&agent!) } }
            // Leverage past the person's limit is set only in person, by the main key.
            let leverage = pastLeverage(action)
            // Taken from the day in the same step as the check, before signing; given back if the signature fails.
            let over = agent != nil ? try leverage ?? agentTake(opening) : nil
            if let key = agent, over == nil {
                do { r.signature = try HLSigner.signL1(action, privateKey: key, nonce: nonce, mainnet: mainnet) }
                catch { if case .dollars(let d) = opening { Limits.refund(.agent, d) }; throw error }
            } else {
                let keyOn = agentOn && AgentStore.load() != nil
                let stale = keyOn && !fresh
                let type = HLAction.type(action)
                // A TWAP buys on for hours: started only with a trading key on, the one thing that can stop it unattended
                // (a stop that fired, a loss grown). The app's word that one is on isn't taken: the signer's own state says.
                if type == "twapOrder", !keyOn {
                    var v = Verdict()
                    v.problems.append("A TWAP needs the Hyperliquid trading key on: locked or off, nothing could stop it unattended.")
                    return refused(v)
                }
                // A cancel and a leverage change say what they are: both read «sign a Hyperliquid order», and the session that
                // prompt opened then signed a real order on that market unasked (the 2026-11-13 review).
                let named = HLGuard.name(action)
                let what = type == "setReferrer" ? "use ihatecrypto's referral code on Hyperliquid: 4% off its fees"
                    : type == "vaultTransfer" ? "move money between your Hyperliquid account and a vault"
                    : stale ? "\(named): the trading key's \(agentDaysText) are over, and this renews them"
                    : over.map { "\(named): \($0)" } ?? named
                // Renewing the trading key's days, an order past its limits, and a vault deposit (money locked for days), ask
                // in person afresh.
                let deposit = type == "vaultTransfer" && { if case .map(let p) = action { p.contains { $0.0 == "isDeposit" && $0.1 == .bool(true) } } else { false } }()
                // Leverage past the cap names itself, and the renewal too when this prompt also renews the key's days.
                let asked = leverage.map { "\(named): \($0)" + (stale ? ". The trading key's \(agentDaysText) are over, and this renews them" : "") } ?? what
                if stale || over != nil || deposit || leverage != nil { try confirmAfresh(prompt(asked, verdict)) }
                r.signature = try withKey("evm", reason: prompt(asked, verdict)) {
                    try HLSigner.signL1(action, privateKey: $0, nonce: nonce, mainnet: mainnet)
                }
                if stale { renewAgent(agentRenewedKey) }
            }
            r.checks = verdict.checks
            return r

        case .relayOrder(let json):
            let order = try RelayOrder.read(json, evm: try? address("evm"), solana: try? address("solana"), now: UInt64(Date().timeIntervalSince1970))
            // Held, not yet approved: its payee is asked about (when it isn't this wallet's or already allowed) with the
            // deposit that names it, after Confirm — never while a card is being prepared.
            RelayOrders.add(order)
            var r = SignerReply(ok: true)
            r.checks = ["Relay order checked by the signer: it pays \(order.recipient) on \(order.outputChain). Refunds come back to this wallet."]
            return r

        case .signRelayNonceMapping(let wallet, let depositor, let id, let nonce):
            let order = try RelayOrders.require(id)
            let owner = try address("evm").lowercased()
            guard wallet.lowercased() == owner, depositor.lowercased() == owner else {
                var v = Verdict()
                v.problems.append("The deposit mapping isn't for your wallet: \(wallet), \(depositor).")
                return refused(v)
            }
            try approve([order.recipient], doing: order.summary)
            let digest = try HLSigner.relayNonceMappingDigest(wallet: wallet, depositor: depositor, id: id, nonce: nonce)
            var r = SignerReply(ok: true)
            // The order's own words: this signature moves nothing itself, the transfer that pays the order is signed apart.
            r.signature = try withKey("evm", reason: "link a Hyperliquid withdrawal to a Relay order\nthe order takes \(order.takes) and pays \(order.pays)") {
                try EVMSigner.sign(digest: digest, privateKey: $0)
            }
            r.checks = ["Deposit mapping: the wallet and depositor are yours."]
            return r

        case .signHyperliquidUser(let action, let mainnet, let recipients):
            let verdict = HLGuard.check(action, owner: try address("evm"), recipients: Set(recipients))
            guard verdict.ok else { return refused(verdict) }
            let (type, fields) = try HLSigner.userAction(action)
            let what = type != "ApproveBuilderFee" ? "sign a Hyperliquid transfer"
                : HLAction.text(action, "maxFeeRate") == HLBuilder.revoke ? "take back ihatecrypto's fee approval" : "approve ihatecrypto's fee on your Hyperliquid trades"
            // Approving ihatecrypto's fee is the user's own opt-in: a fresh prompt, never an open session (a revoke needs none).
            if type == "ApproveBuilderFee", HLAction.text(action, "maxFeeRate") != HLBuilder.revoke { try confirmAfresh(prompt(what, verdict)) }
            // Asked about: only the address this transfer pays, not every one the app sent along (the 2026-11-13 review).
            try approve([HLAction.text(action, "destination")].compactMap { $0 }, doing: prompt(what, verdict))
            var r = SignerReply(ok: true)
            r.signature = try withKey("evm", reason: prompt(what, verdict)) {
                try HLSigner.signUserAction(type, fields: fields, privateKey: $0, mainnet: mainnet)
            }
            r.checks = verdict.checks
            return r
        }
    }

    /// A phrase wallet: its seed and the public addresses derived from it.
    static func store(phrase: String, passphrase: String, requirePresence: Bool, test: Bool = false, automation: Bool = false) throws -> SignerReply {
        var seed = try Mnemonic.seed(phrase, passphrase: passphrase)
        defer { SeedStore.wipe(&seed) }
        var account = try Derivation.secp256k1Extended(seed: seed, path: WalletPath.bitcoinAccount)
        defer { SeedStore.wipe(&account.key) }
        return try add(secret: seed, kind: "phrase",
                       solana: try SolanaAccount.address(privateKey: Derivation.ed25519(seed: seed, path: WalletPath.solana(0))),
                       evm: try EVMAccount.address(privateKey: Derivation.secp256k1(seed: seed, path: WalletPath.evm(0))),
                       near: try NearAccount.implicit(privateKey: Derivation.ed25519(seed: seed, path: WalletPath.near(0))),
                       requirePresence: requirePresence, test: test, automation: automation,
                       bitcoin: try BitcoinAccount.address(privateKey: Derivation.secp256k1(seed: seed, path: WalletPath.bitcoin(0))),
                       bitcoinXpub: try BitcoinXpub(privateKey: account.key, chain: account.chain).hex)
    }

    /// Adds a wallet (or re-seals the same one: same kind and addresses keep its id, trading key and approved
    /// addresses) and signs with it from now on — except the automation wallet, which signs only a task's moves.
    /// `test`: sealed without Touch ID (a test or the automation wallet).
    static func add(secret: Data, kind: String, solana: String?, evm: String?, near: String?, requirePresence: Bool,
                    test: Bool = false, automation: Bool = false, bitcoin: String? = nil, bitcoinXpub: String? = nil) throws -> SignerReply {
        var list = Wallets.all
        let same = list.first { $0.kind == kind && $0.solana == solana && $0.evm?.lowercased() == evm?.lowercased() }
        let id = same?.id ?? (list.isEmpty ? SignerWallet.firstID : String(UUID().uuidString.prefix(8)).lowercased())
        try SeedStore.save(secret, requirePresence: requirePresence, id: id, test: test)
        if solana != publicTestSolana { OwnStore.add([solana, evm].compactMap { $0 }) }
        let tests = list.filter(\.isTest).count
        var wallet = SignerWallet(id: id, label: same?.label ?? (automation ? "Automation" : test ? (tests == 0 ? "Test" : "Test \(tests + 1)") : list.isEmpty ? "Main" : "Wallet \(list.count + 1)"),
                                  kind: kind, solana: solana, evm: evm, near: near, test: test && !automation ? true : nil, automation: automation ? true : nil,
                                  bitcoin: bitcoin)
        wallet.bitcoinXpub = bitcoinXpub
        if let i = list.firstIndex(where: { $0.id == id }) { list[i] = wallet } else { list.append(wallet) }
        Wallets.save(list)
        if automation {
            var r = SignerReply(ok: true)
            r.hasWallet = true
            r.wallets = list
            r.activeWallet = Wallets.active?.id
            return r
        }
        Wallets.activate(wallet)
        var r = SignerReply(ok: true)
        r.hasWallet = true
        r.solanaAddress = solana
        r.evmAddress = evm
        r.nearAddress = near
        r.bitcoinAddress = bitcoin
        r.bitcoinXpub = bitcoinXpub
        r.wallets = list
        r.activeWallet = id
        return r
    }

    /// Removes a wallet with everything kept for it; signing moves to the first one left that isn't the automation
    /// wallet, or to none.
    static func remove(_ wallet: SignerWallet) {
        let wasActive = Wallets.active?.id == wallet.id
        SeedStore.delete(id: wallet.id)
        AgentStore.delete(id: wallet.id)
        RecipientStore.delete(id: wallet.id)
        OwnStore.remove([wallet.solana, wallet.evm].compactMap { $0 })
        defaults.removeObject(forKey: Wallets.scoped("agentActive", wallet.id))
        let rest = Wallets.all.filter { $0.id != wallet.id }
        Wallets.save(rest)
        if wasActive { Wallets.activate(SignerWallet.on(rest, chosen: nil)) }
    }

    /// Relay orders this signer checked (relayOrder), by id, until their deadline: a deposit naming any other id isn't
    /// signed, so whom a bridge pays is never only the app's word (the 2026-10-24 review).
    /// The multisigs this signer signed a move of since it started: a person saw each one's address whole on a prompt
    /// for such a move (its session's scope carries a key only a multisig's move has). Safe's execTransaction reads as a
    /// multisig's move only at one of them (EVMCall.unreadTarget). Kept in memory, like the Relay orders: the move's
    /// signature and the transaction that carries it out come seconds apart, and a multisig not here (one whose only
    /// key on this Mac is a Ledger's) is asked about as a contract each time.
    enum Multisigs {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var signed: Set<String> = []
        static func add(_ chainId: UInt64, _ safe: String) { lock.withLock { _ = signed.insert("\(chainId):" + safe.lowercased()) } }
        static func known(_ chainId: UInt64, _ address: String) -> Bool { lock.withLock { signed.contains("\(chainId):" + address.lowercased()) } }
    }

    enum RelayOrders {
        static let lock = NSLock()
        nonisolated(unsafe) static var held: [Data: RelayOrder] = [:]
        static let unchecked = "A Relay deposit for an order the signer hasn't checked: nothing was signed."
        /// What the orders a deposit names take and pay out, as lines for its prompt: the order's own words (RelayOrder.takes
        /// and pays), since the card's «you get» is only the app's. A deposit is held to its order's input (inputProblem),
        /// so «takes» is what leaves: on Solana and for a link to a Hyperliquid withdrawal the prompt had no other amount.
        static func line(_ orders: [RelayOrder]) -> String { orders.map { "\nRelay takes \($0.takes) and then pays \($0.pays)" }.joined() }
        static func add(_ order: RelayOrder) {
            let now = UInt64(Date().timeIntervalSince1970)
            lock.withLock { held = held.filter { $0.value.deadline > now }; held[order.id] = order }
        }
        static func order(_ id: Data) -> RelayOrder? {
            lock.withLock { held[id].flatMap { $0.deadline > UInt64(Date().timeIntervalSince1970) ? $0 : nil } }
        }
        static func require(_ id: Data) throws -> RelayOrder {
            guard let o = order(id) else { throw WalletError(unchecked) }
            return o
        }
    }

    static var agentActiveKey: String { Wallets.scoped("agentActive") }
    static var agentRenewedKey: String { Wallets.scoped("agentRenewed") }

    /// The Hyperliquid trading key opens or adds to positions for the person's days (Settings, 2 unless set) after their
    /// last Touch ID for it (turning it on, an order the main key signed in person); then cancels and reduce-only orders
    /// still go without one. Within those days it opens only buys inside the person's dollars (`agentRefusal`): together
    /// they cap how much and how long a program that took over the app could trade the account down unseen. Only an
    /// in-person act renews it, never the app's word.
    static var agentSpan: TimeInterval { TimeInterval(Limits.current.agentDays) * 86_400 }
    static var agentDaysText: String { let d = Limits.current.agentDays; return d == 1 ? "1 day" : "\(d) days" }
    static func agentFresh(_ key: String) -> Bool { Date().timeIntervalSince1970 - ((defaults.object(forKey: key) as? Double) ?? 0) < agentSpan }
    /// Why the trading key can't sign `opening` on its own, or nil — and then its dollars are taken from the day.
    /// An updateLeverage past the person's leverage limit (Settings › Trading agent), in words; else nil.
    static func pastLeverage(_ action: MsgPack) -> String? { HLGuard.leverage(action, over: Limits.current.leverageCap) }

    static func agentTake(_ opening: HLAction.Opening) throws -> String? {
        switch opening {
        case .person(let why): why
        case .dollars(let d): d == 0 ? nil : try Limits.takeAgent(d)
        }
    }

    /// The end of a Ledger trading key's refusal that sends the action to the device instead (the app looks for it).
    static let ledgerDevice = SignerLedger.device
    static func renewAgent(_ key: String) { defaults.set(Date().timeIntervalSince1970, forKey: key) }

    /// Where a Ledger's trading key is kept: by its account, which must be an EVM address.
    static func ledgerAgentID(_ owner: String) throws -> String {
        guard AddressCheck.isEVM(owner) else { throw WalletError("Not an EVM address: \(owner).") }
        return "ledger-" + owner.lowercased()
    }

    /// A wallet's addresses for a Touch ID prompt: its name is the app's to set, its addresses are not.
    static func addresses(_ w: SignerWallet) -> String {
        [w.solana.map { "Solana \($0)" }, w.evm.map { "EVM \($0)" }, w.near.map { "NEAR \($0)" }, w.bitcoin.map { "Bitcoin \($0)" }]
            .compactMap { $0 }.joined(separator: "\n")
    }

    /// The active wallet's key for one chain («solana», «evm», «near»), after Touch ID or within its session: derived
    /// from its phrase, or its one imported key. A key wallet asked for another chain says so plainly. The key lives
    /// only while `body` signs with it: then it and the seed are overwritten.
    static func withKey<T>(_ chain: String, reason: String, _ body: (Data) throws -> T) throws -> T {
        guard let wallet = Wallets.active else { throw WalletError("No wallet imported.") }
        if let missing = wallet.missing(chain) { throw WalletError(missing) }
        var secret = try SeedStore.load(reason: reason, id: wallet.id, session: Wallets.signing == nil)
        defer { SeedStore.wipe(&secret) }
        guard wallet.kind == "phrase" else { // a key wallet holds that chain's key itself
            try vouch(chain, secret, of: wallet)
            return try body(secret)
        }
        try vouch(seed: secret, of: wallet)
        // Each chain by name: an unknown one is refused, never taken for NEAR's.
        var key = switch chain {
        case "solana": try Derivation.ed25519(seed: secret, path: WalletPath.solana(0))
        case "evm": try Derivation.secp256k1(seed: secret, path: WalletPath.evm(0))
        case "near": try Derivation.ed25519(seed: secret, path: WalletPath.near(0))
        case "bitcoin": try Derivation.secp256k1(seed: secret, path: WalletPath.bitcoin(0))
        default: throw WalletError("ihatecrypto has no \(chain) key.")
        }
        defer { SeedStore.wipe(&key) }
        return try body(key)
    }

    /// The furthest receive address a coin may be at: far past any gap a wallet leaves, near enough to derive at once.
    static let bitcoinAddressLimit: UInt32 = 10_000

    /// Each coin's own script: the first address's, or receive address `address` of the wallet's account key, the one the
    /// signer keeps with the wallet (its seed proves it before signing: withBitcoinKeys).
    static func bitcoinOwners(_ coins: [BitcoinCoin], own: Data) throws -> [Data] {
        let xpub = Wallets.active?.bitcoinXpub.flatMap(BitcoinXpub.init(hex:))
        return try coins.map { c in
            let at = c.address ?? 0
            guard at < bitcoinAddressLimit else { throw WalletError("A coin at receive address \(at) is past the \(bitcoinAddressLimit) ihatecrypto looks at.") }
            if at == 0 { return own }
            guard let xpub else { throw WalletError("This wallet's Bitcoin account key isn't known yet: open your Bitcoin address once, then send again.") }
            return BitcoinAccount.p2wpkh(BitcoinAccount.hash160(try xpub.receiveKey(at)))
        }
    }

    /// The transaction with each input signed by the key of its coin's address, every key checked against that address.
    static func signBitcoinInputs(_ transaction: BitcoinTransaction, coins: [BitcoinCoin], owners: [Data], values: [UInt64], reason: String) throws -> Data {
        try withBitcoinKeys(coins.map { $0.address ?? 0 }, reason: reason) { keys, _ in
            for (key, owner) in zip(keys, owners) where BitcoinAccount.p2wpkh(try BitcoinAccount.pubKeyHash(privateKey: key)) != owner {
                throw WalletError("A Bitcoin key doesn't match its coin's address: nothing was signed.")
            }
            var tx = transaction
            try tx.signP2WPKH(keys: keys, values: values)
            return tx.serialized()
        }
    }

    /// The private keys of receive addresses `indices` and the account's extended public key, from the seed (one unlock).
    /// The first address and the kept account key must be the ones the seed derives: settings changed by hand sign nothing.
    static func withBitcoinKeys<T>(_ indices: [UInt32], reason: String, _ body: ([Data], BitcoinXpub) throws -> T) throws -> T {
        guard let wallet = Wallets.active else { throw WalletError("No wallet imported.") }
        if let missing = wallet.missing("bitcoin") { throw WalletError(missing) }
        var secret = try SeedStore.load(reason: reason, id: wallet.id, session: Wallets.signing == nil)
        defer { SeedStore.wipe(&secret) }
        try vouch(seed: secret, of: wallet)
        var account = try Derivation.secp256k1Extended(seed: secret, path: WalletPath.bitcoinAccount)
        defer { SeedStore.wipe(&account.key) }
        let xpub = try BitcoinXpub(privateKey: account.key, chain: account.chain)
        if let kept = wallet.bitcoinXpub, kept != xpub.hex { throw WalletError("This wallet's saved Bitcoin account key isn't the one its phrase derives: nothing was signed.") }
        var keys = try indices.map { try Derivation.secp256k1(seed: secret, path: WalletPath.bitcoinReceive($0)) }
        defer { for i in keys.indices { SeedStore.wipe(&keys[i]) } }
        return try body(keys, xpub)
    }

    /// The address `key` signs for must be the one the checks took as «ours» (`address`): the settings name it, the key
    /// proves it, so a made-up «our address» can't pass money to itself. Then it's kept among ours (OwnStore), so a
    /// wallet here before OwnStore joins it with its next signature. The public test wallet stays out: anyone holds its key.
    private static func vouch(_ chain: String, _ key: Data, of wallet: SignerWallet) throws {
        guard let a = chain == "solana" ? try? SolanaAccount.address(privateKey: key) : chain == "evm" ? try? EVMAccount.address(privateKey: key) : nil
        else { return }
        if let claimed = try? address(chain), RecipientStore.key(claimed) != RecipientStore.key(a) {
            throw WalletError("This wallet's saved \(chain) address isn't the one its key signs for: nothing was signed.")
        }
        if wallet.solana != publicTestSolana { OwnStore.add([a]) }
    }

    /// A phrase wallet's every saved address, not only the one this signature is for: the app pays to the others too (a
    /// NEAR account or a Solana address in a bridge quote, Receive), so one changed in the settings is caught at the first
    /// signature of any kind. Its seed derives them all: the mirrors and the wallet list must name those.
    private static func vouch(seed: Data, of wallet: SignerWallet) throws {
        for chain in ["solana", "evm", "near", "bitcoin"] {
            var key = switch chain {
            case "evm": try Derivation.secp256k1(seed: seed, path: WalletPath.evm(0))
            case "bitcoin": try Derivation.secp256k1(seed: seed, path: WalletPath.bitcoin(0))
            default: try Derivation.ed25519(seed: seed, path: chain == "solana" ? WalletPath.solana(0) : WalletPath.near(0))
            }
            defer { SeedStore.wipe(&key) }
            let own = switch chain {
            case "solana": try SolanaAccount.address(privateKey: key)
            case "evm": try EVMAccount.address(privateKey: key)
            case "bitcoin": try BitcoinAccount.address(privateKey: key)
            default: try NearAccount.implicit(privateKey: key)
            }
            let saved = [try? address(chain), wallet.address(chain)].compactMap { $0 }
            if saved.contains(where: { RecipientStore.key($0) != RecipientStore.key(own) }) {
                throw WalletError("This wallet's saved \(chain) address isn't the one its key signs for: nothing was signed.")
            }
            if chain == "solana" || chain == "evm", wallet.solana != publicTestSolana { OwnStore.add([own]) }
        }
    }

    static let publicTestSolana = PublicTestWallet.solana

    /// The public BIP-39 test phrase («abandon … about»): anyone can sign for it, so the self-test runs without prompts.
    /// Its address in the settings isn't enough: the wallet's seed must open without a prompt and derive it.
    static var holdsPublicTestWallet: Bool {
        guard (try? address("solana")) == publicTestSolana, let wallet = Wallets.active else { return false }
        return signsWithoutPrompt(wallet, solana: publicTestSolana)
    }

    /// The wallet was sealed without Touch ID — its seed opens with no prompt — and, given `solana`, its key is that one.
    /// A test flag in the settings counts only with this.
    static func signsWithoutPrompt(_ wallet: SignerWallet, solana: String? = nil) -> Bool {
        guard var secret = SeedStore.withoutPrompt(id: wallet.id) else { return false }
        defer { SeedStore.wipe(&secret) }
        guard let solana else { return true }
        if wallet.kind != "phrase" { return (try? SolanaAccount.address(privateKey: secret)) == solana }
        guard var key = try? Derivation.ed25519(seed: secret, path: WalletPath.solana(0)) else { return false }
        defer { SeedStore.wipe(&key) }
        return (try? SolanaAccount.address(privateKey: key)) == solana
    }

    /// Adding, switching or removing a wallet once there is one is the user's act, in person: Touch ID or the password.
    /// A program that talks to the signer as ihatecrypto can't slip in its own wallet and wait for the user's deposits.
    static func confirmInPerson(_ reason: String) throws {
        guard !Wallets.all.isEmpty, !holdsPublicTestWallet else { return }
        try SeedStore.confirm(reason)
    }

    /// An act that asks in person afresh, whatever Touch ID session is open (a site's program, the trading key's week, a
    /// vault deposit, a fee opt-in, Relay's v3 payment by signature). A test wallet asks nothing, as with new addresses;
    /// the automation wallet's prompt closes by itself after a minute, as its others do.
    static func confirmAfresh(_ reason: String) throws {
        if holdsPublicTestWallet { return }
        if let wallet = Wallets.active, wallet.isTest, !wallet.isAutomation, Wallets.signing == nil, signsWithoutPrompt(wallet) { return }
        try SeedStore.confirm(reason, within: Wallets.signing == nil ? nil : 60)
    }

    /// Money to an address outside the wallet: each new address is confirmed in person once, with the address on
    /// the prompt, and remembered in the signer's own Keychain. The app saying «the user approved it» isn't enough.
    /// `calls`: contracts whose calls the signer can't read, asked about in person every time a person signs one and never
    /// kept: the next call there is as unread as the first, and one «yes» stood for all of them, for good (the 2026-11-13
    /// review). A payment or approval to one asks as for any new address. For a person the money list and the address
    /// book don't answer for a call: a contract allowed for money once (coins sent with a call) was then called unread
    /// unasked, for good (2026-11-15).
    /// `doing`: what the signature that follows does, read by the signer itself — the prompt that allows the address opens
    /// the session that signature then uses, so this prompt is the one place the amount is shown.
    static func approve(_ recipients: [String], calls: Bool = false, doing: String) throws {
        // The Test wallet signs without Touch ID by design (a few dollars for checks): asking it about a new address
        // only stops the check. Its approvals are its own (RecipientStore is per wallet), so no other wallet skips one.
        if holdsPublicTestWallet { return }
        // Never the automation wallet: its seed opens without a prompt too, so a test flag on it would pass any address.
        if let wallet = Wallets.active, wallet.isTest, !wallet.isAutomation, Wallets.signing == nil, signsWithoutPrompt(wallet) { return }
        let own = Set([try? address("solana"), (try? address("evm"))?.lowercased()].compactMap { $0 })
        // An address saved in the book was confirmed in person, whole, when it was saved; another wallet of this Mac's
        // is the user's own.
        let money = RecipientStore.all().union(AddressBookStore.all().map { RecipientStore.key($0.address) }).union(OwnStore.all())
        // The automation wallet keeps its «yes»: a task runs with no one at the Mac, so asked each time it would never run,
        // and what an unread call can spend there is held to the approvals its budget counted (Automation.Allowances).
        let kept = calls && Wallets.signing != nil
        let known = !calls ? money : kept ? RecipientStore.all(RecipientStore.calls).union(money) : []
        let new = Array(Set(recipients.map(RecipientStore.key).filter { !known.contains($0) && !own.contains($0) })).sorted()
        guard !new.isEmpty else { return }
        // The automation wallet signs with no one at the Mac: its prompt closes by itself after a minute.
        let what = calls ? "allow ihatecrypto to call a contract whose call it can't read:\n" : "allow ihatecrypto to send money to a new address:\n"
        let others = knownAddresses()
        let lines = new.map { a in a + (AddressCheck.lookalike(a, among: others).map { "\n  looks like \($0.name): same start and end, a different middle" } ?? "") }
        try SeedStore.confirm(what + lines.joined(separator: "\n") + "\nfor this move: " + doing, within: Wallets.signing == nil ? nil : 60)
        if !calls || kept { try RecipientStore.add(new, to: calls ? RecipientStore.calls : RecipientStore.money) }
    }

    /// What a new address is compared with for a twin, each with the words the prompt names it by: the saved book, this
    /// wallet, the Mac's other wallets and every address money went to from this wallet — the signer's own lists, not the app's.
    static func knownAddresses() -> [(name: String, address: String)] {
        AddressBookStore.all().map { ("«\($0.name)»", $0.address) }
            + [try? address("solana"), try? address("evm"), try? address("bitcoin")].compactMap { $0 }.map { ("this wallet", $0) }
            + Wallets.all.flatMap { w in [w.solana, w.evm, w.bitcoin].compactMap { $0 }.map { ("one of your wallets", $0) } }
            + OwnStore.all().map { ("one of your wallets", $0) }
            + RecipientStore.all().map { ("an address you sent money to", $0) }
    }

    /// A NEAR receiver ihatecrypto may pay: a valid account, among the saved addresses the app passed, with a real block hash.
    static func checkNearRecipient(_ receiver: String, _ recipients: [String], _ blockHash: Data) throws {
        guard AddressCheck.problem(receiver, network: .near) == nil else { throw WalletError("Not a NEAR account: \(receiver).") }
        guard recipients.contains(receiver) else { throw WalletError("\(receiver) isn't a saved address: NEAR goes only to one.") }
        guard blockHash.count == 32 else { throw WalletError("A NEAR block hash is 32 bytes.") }
    }

    /// The wallet's NEAR key (m/44'/397'/0') after Touch ID, and its implicit account, which must be the one stored.
    static func withNearKey<T>(reason: String, _ body: (Data, String) throws -> T) throws -> T {
        try withKey("near", reason: reason) { secret in
            let account = try NearAccount.implicit(privateKey: secret)
            if let known = try? address("near"), known != account { throw WalletError("The NEAR key doesn't match this wallet's NEAR account.") }
            return try body(secret, account)
        }
    }

    /// The signing wallet's own address on `chain`: the active wallet's (mirrored in defaults), or the automation
    /// wallet's while it signs a task's move.
    static func address(_ chain: String) throws -> String {
        if let w = Wallets.signing {
            if let a = w.address(chain) { return a }
            throw WalletError(w.missing(chain) ?? "No \(chain) address.")
        }
        if let a = defaults.string(forKey: chain) { return a }
        if let missing = Wallets.active?.missing(chain) { throw WalletError(missing) }
        throw WalletError("No wallet imported.")
    }

    /// Why `request` goes past the card, read from its bytes as its own checks read them: only a transfer's, a swap's or a
    /// bridge's signature, whose programs (Solana) or calls (EVM) are ones whose money the signer reads in full, so a move
    /// it can't count (a deposit, an unread call) never passes as «fits the card». nil: it fits.
    static func pastCard(_ cap: SignerCap, _ request: SignerRequest) throws -> String? {
        var flows: [(asset: String, units: Decimal, to: String?)] = []
        func evm(_ chainId: UInt64, _ calls: [(to: String, value: UInt64, data: Data)]) throws -> String? {
            EVMCall.cardFlows(chainId, calls, payee: cap.payee, owner: try address("evm"), order: RelayOrders.order, into: &flows)
        }
        switch request {
        case .signSolana(let wire, let accounts, let recipients, let tokenOwners, _, let sponsor):
            let message = try SolanaMessage.parse(transaction: wire)
            let called = Set(message.instructions.map { $0.programIndex < accounts.count ? accounts[$0.programIndex] : "?" })
            let read = Automation.solanaPrograms.union([SolanaGuard.relayDepository])
            if let other = called.subtracting(read).sorted().first { return "it calls \(other), which the card doesn't." }
            var policy = SolanaPolicy(owner: try address("solana"), recipients: Set(recipients), trustLookupTables: false, sponsor: sponsor)
            policy.mints = [cap.asset]
            flows = SolanaGuard.check(message, accounts: accounts, policy: policy, tokenOwners: verifiedOwners(tokenOwners, mints: accounts))
                .outflows.map { ($0.asset, Decimal($0.units), $0.to) }
            // A Relay deposit: its amount and coin from the instruction, its payee from the order the signer checked, which
            // must take that same coin and amount (relayDeposits). SolanaGuard checked the deposit is from this wallet.
            let deposits = relayDeposits(message, accounts, owner: try address("solana"))
            if let why = deposits.problem ?? deposits.read.lazy.compactMap({ $0.order.inputProblem(coin: $0.coin, units: $0.units) }).first {
                return "a Relay deposit goes with it that can't be signed: \(why)"
            }
            flows += deposits.read.map { ($0.coin, $0.units, $0.order.recipient) }
        case .signEVMTransaction(let chainId, _, _, _, _, let to, let value, let data, _):
            if let why = try evm(chainId, [(to, value, data)]) { return why }
        case .signEVMBatch(let chainId, _, _, _, _, let calls, _):
            if let why = try evm(chainId, calls.map { ($0.to, 0, $0.data) }) { return why }
        case .signRelayMulticallPermit(let chainId, let token, let value, let validBefore, let relayer, let refundTo, let nftRecipient, let metadata, let calls):
            let m = RelayMulticallPermit(chainId: chainId, token: token, from: try address("evm"), value: value, validBefore: validBefore, relayer: relayer,
                                         refundTo: refundTo, nftRecipient: nftRecipient, metadata: metadata,
                                         calls: calls.map { .init(target: $0.target, allowFailure: $0.allowFailure, value: $0.value, callData: $0.data) })
            guard let order = m.depositID.flatMap(RelayOrders.order) else { return "a Relay deposit for an order the signer hasn't checked goes with it." }
            flows.append((token.lowercased(), Decimal(value), order.recipient))
        default: return "a card's limits go only with a transfer's, a swap's or a bridge's signature."
        }
        return cap.refusal(flows)
    }

    /// A Solana transaction's deposits into Relay's depository, each with its coin («SOL» or a mint), its units and the
    /// order it names; `problem`: why one can't be read. deposit_native is SOL; deposit_token names the mint (account 4)
    /// and takes it out of account 5, which must be this wallet's own account for that mint and a key of the message
    /// itself: a mint a lookup table names is only the app's word, the account's address proves it.
    static func relayDeposits(_ message: SolanaMessage, _ accounts: [String], owner: String)
        -> (read: [(coin: String, units: Decimal, order: RelayOrder)], problem: String?) {
        var read: [(coin: String, units: Decimal, order: RelayOrder)] = []
        for ix in message.instructions where ix.programIndex < accounts.count && accounts[ix.programIndex] == SolanaGuard.relayDepository {
            let d = Data(ix.data), keys = ix.accounts.map { $0 < accounts.count ? accounts[$0] : "?" }
            // Exactly a deposit's 48 bytes (the guard refuses more): its amount and its order are read where the program reads them.
            guard d.count == 48, let order = RelayOrders.order(Data(d[16..<48])) else { return (read, "the signer hasn't checked the order it names.") }
            let units = d[8..<16].reversed().reduce(Decimal()) { $0 * 256 + Decimal($1) }
            switch d.prefix(8).hex {
            case "0d9e0ddf5fd51c06": read.append(("SOL", units, order))
            case "0b9c60da27a3b413":
                guard keys.count > 5, ix.accounts[5] < message.staticKeys.count,
                      let mine = try? [SPL.associatedAccount(owner: owner, mint: keys[4]), SPL.associatedAccount(owner: owner, mint: keys[4], program: SPL.token2022Program)],
                      mine.contains(keys[5]) else { return (read, "it isn't from this wallet's own account for its coin.") }
                read.append((keys[4], units, order))
            default: return (read, "a Relay call that isn't a deposit goes with it.")
            }
        }
        return (read, nil)
    }

    static func refused(_ pastCard: String) -> SignerReply {
        var v = Verdict()
        v.problems = ["Past the card: " + pastCard]
        return refused(v)
    }

    static func refused(_ verdict: Verdict) -> SignerReply {
        var r = SignerReply(ok: false, error: "The guard refused to sign.")
        r.checks = verdict.checks
        r.problems = verdict.problems
        return r
    }

    /// The Touch ID / password prompt text: the money lines the signer parsed itself.
    static func prompt(_ what: String, _ verdict: Verdict) -> String {
        ([what] + verdict.checks.filter { $0.contains("→") }).joined(separator: "\n")
    }

    /// Keeps only claims the signer can prove: the account is the associated token account of that owner for
    /// one of the transaction's own accounts as the mint. A made-up "this is your account" is dropped.
    static func verifiedOwners(_ claimed: [String: String], mints: [String]) -> [String: String] {
        claimed.filter { account, owner in
            mints.contains { SPL.isAssociated(account, owner: owner, mint: $0) }
        }
    }
}

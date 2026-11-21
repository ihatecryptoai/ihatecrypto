import CryptoKit
import EVMChain
import Foundation
import HyperliquidSigning
import SignerAPI
import SolanaChain
import TradeExecution
import TxGuard
import WalletCore

/// A Ledger as the wallet a move signs with. The same guard the signing process runs checks each request first, then
/// the device shows it and waits for the person's buttons. What comes back is checked against the Ledger's own
/// address before it is used, so a swapped or confused device can't slip a stranger's signature into a move.
public struct LedgerSigner: TradeSigner {
    public let device: LedgerDevice
    public let wallet: TradeWallet
    public var evmPath = LedgerDevice.evmPath
    public var solanaPath = LedgerDevice.solanaPath
    /// «Nano S Plus», «Flex»…: Ledger's certificates are per model.
    public var model: String?
    /// What the person has to do on the device now («Open the Solana app…», «Review … on your Ledger»); nil when done.
    public let prompt: @Sendable (String?) -> Void
    /// The trading key the Ledger approved for its Hyperliquid account, in the signing process: orders, cancels and
    /// leverage go there without the device. Nil while there is none or it is paused. It answers nil for what the
    /// device must sign instead (a short, an order past the person's limits).
    public var agent: (@Sendable (MsgPack, UInt64) async throws -> EVMSignature?)?
    /// The Ledger's BIP-84 account, read from its Bitcoin app: nil until a Bitcoin command read it.
    public var bitcoin: LedgerBitcoinAccount?

    public init(device: LedgerDevice, wallet: TradeWallet, evmPath: String = LedgerDevice.evmPath, solanaPath: String = LedgerDevice.solanaPath,
                model: String? = nil, agent: (@Sendable (MsgPack, UInt64) async throws -> EVMSignature?)? = nil,
                bitcoin: LedgerBitcoinAccount? = nil, prompt: @escaping @Sendable (String?) -> Void = { _ in }) {
        (self.device, self.wallet, self.evmPath, self.solanaPath, self.model, self.agent, self.prompt) = (device, wallet, evmPath, solanaPath, model, agent, prompt)
        self.bitcoin = bitcoin
    }

    // MARK: Bitcoin

    /// Native bitcoin from the Ledger's own addresses: the same plan the signing process builds (BitcoinSpend: every
    /// coin read from the transaction that made it, money only to a saved address, the change to the first address, the
    /// fee under what's sent), then the device shows each output and the fee and signs. Each signature is checked
    /// against the address of its coin before the transaction is used.
    public func signBitcoin(coins: [BitcoinCoin], to: String, amount: UInt64?, feeRate: UInt64, recipients: [String]) async throws -> Data {
        let (account, owners, change) = try bitcoinOwners(coins)
        guard recipients.contains(to), let pays = BitcoinAccount.script(paying: to) else { throw ExecutionError("\(to) isn't a saved Bitcoin address: bitcoin goes only to one.") }
        guard pays != change, !owners.contains(pays) else { throw ExecutionError("That is one of this Ledger's own Bitcoin addresses.") }
        let spent = try BitcoinSpend.read(zip(coins, owners).map { ($0.transaction, $0.index, $1) })
        let plan = try BitcoinSpend.plan(coins: spent, to: pays, amount: amount, change: change, feeRate: feeRate)
        guard plan.fee < plan.sent else { throw ExecutionError("The network fee of \(BitcoinAccount.btc(plan.fee)) BTC would be more than the \(BitcoinAccount.btc(plan.sent)) BTC sent: nothing was signed.") }
        return try await signBitcoinOnDevice(plan.transaction, coins: coins, values: plan.values, change: change, account: account,
                                             what: "\(BitcoinAccount.btc(plan.sent)) BTC to \(to), network fee \(BitcoinAccount.btc(plan.fee)) BTC")
    }

    /// A higher fee for the Ledger's own waiting send: the replacement BitcoinSpend.bump builds (it checks the Ledger's
    /// own signatures on the original first), signed on the device.
    public func bumpBitcoin(original: Data, coins: [BitcoinCoin], feeRate: UInt64) async throws -> Data {
        let (account, owners, change) = try bitcoinOwners(coins)
        let old = try BitcoinTransaction.parse(original)
        let spent = try BitcoinSpend.read(zip(coins, owners).map { ($0.transaction, $0.index, $1) })
        let bump = try BitcoinSpend.bump(old, spent: spent, owners: owners, change: change, feeRate: feeRate)
        return try await signBitcoinOnDevice(bump.transaction, coins: coins, values: spent.map(\.value), change: change, account: account,
                                             what: "the same send again, network fee \(BitcoinAccount.btc(bump.oldFee)) → \(BitcoinAccount.btc(bump.fee)) BTC")
    }

    /// The account, each coin's own script (by the receive address it's at) and the change's (the first address).
    func bitcoinOwners(_ coins: [BitcoinCoin]) throws -> (LedgerBitcoinAccount, [Data], Data) {
        guard let account = bitcoin else { throw ExecutionError("This Ledger's Bitcoin account isn't read yet: open the Bitcoin app on it and ask for your Bitcoin address.") }
        let external = try account.key.child(0)
        func script(_ i: UInt32) throws -> Data { BitcoinAccount.p2wpkh(BitcoinAccount.hash160(try external.child(i).key)) }
        let owners = try coins.map { c in
            guard (c.address ?? 0) < 10_000 else { throw ExecutionError("A coin past the receive addresses ihatecrypto looks at.") }
            return try script(c.address ?? 0)
        }
        return (account, owners, try script(0))
    }

    func signBitcoinOnDevice(_ tx: BitcoinTransaction, coins: [BitcoinCoin], values: [UInt64], change: Data, account: LedgerBitcoinAccount, what: String) async throws -> Data {
        let external = try account.key.child(0)
        let inputs = try zip(coins, values).map { c, value in
            let made = try BitcoinTransaction.parse(c.transaction)
            return (previous: made.serialized(witness: false), value: value, script: made.outputs[Int(c.index)].script, address: c.address ?? 0)
        }
        let changeOutput = tx.outputs.firstIndex { $0.script == change }.map { (output: $0, address: UInt32(0)) }
        let signatures = try await onDevice("Bitcoin", what, hash: tx.id) {
            try await device.signBitcoin(tx, inputs: inputs, change: changeOutput, account: account)
        }
        var signed = tx
        for (i, input) in inputs.enumerated() {
            let key = try external.child(input.address).key
            guard let s = signatures.first(where: { $0.input == i && $0.key == key }) else { throw ExecutionError("The Ledger didn't sign every coin. Nothing was sent.") }
            signed.inputs[i].witness = [s.signature, key]
        }
        for i in signed.inputs.indices where !signed.signedP2WPKH(i, by: signed.inputs[i].witness[1], value: values[i]) {
            throw ExecutionError("A signature from the Ledger doesn't verify for its coin. Nothing was sent.")
        }
        return signed.serialized()
    }

    /// `hash`: what the device shows when it can't show the details (blind signing), so the person can compare it
    /// with the one ihatecrypto checked: the Solana message's SHA-256 in base58, the EVM transaction's hash, the
    /// typed data's message hash.
    func onDevice<T: Sendable>(_ app: String, _ what: String, hash: String, _ body: () async throws -> T) async throws -> T {
        defer { prompt(nil) }
        prompt("Open the \(app) app on your Ledger (allow it on the device if it asks).")
        try await device.open(app)
        prompt("Review on your Ledger and approve: \(what). If it shows a hash, it is \(hash.prefix(6))…\(hash.suffix(4)).")
        return try await body()
    }

    static func refuse(_ verdict: Verdict) -> ExecutionError { ExecutionError(verdict.problems.joined(separator: " ")) }

    public func signSolana(_ wire: Data, accounts: [String], recipients: [String], tokenOwners: [String: String]) async throws -> Data {
        let verdict = SolanaGuard.check(try SolanaMessage.parse(transaction: wire), accounts: accounts,
                                        policy: SolanaPolicy(owner: wallet.solana, recipients: Set(recipients)), tokenOwners: tokenOwners)
        guard verdict.ok else { throw Self.refuse(verdict) }
        let payer = try Base58.decode(wallet.solana)
        let (message, slot) = try SolanaTransaction.unsigned(wire, payer: payer)
        let hash = Base58.encode(Data(SHA256.hash(data: message)))
        let transfer = Self.tokenTransfer(try SolanaMessage.parse(transaction: wire), accounts: accounts, owners: recipients + [wallet.solana])
        let what = transfer.map { "a token transfer to \($0.owner.prefix(4))…\($0.owner.suffix(4))" } ?? verdict.checks.first { $0.contains("→") } ?? "a Solana transaction"
        let certificate = transfer == nil ? nil : try? await LedgerDescriptors.trustedNameCertificate(model: model)
        let signature = try await onDevice("Solana", what, hash: hash) {
            // A USDC transfer shows its amount and recipient when Ledger vouches for whose token account it pays;
            // without that (no network, a token Ledger doesn't know), it stays blind-signed.
            if let transfer, let certificate {
                do {
                    try await device.loadCertificate(certificate, app: "Solana")
                    let challenge = try await device.challenge(app: "Solana")
                    let tlv = try await LedgerDescriptors.solanaTokenAccount(owner: transfer.owner, mint: transfer.mint, tokenAccount: transfer.account, challenge: challenge)
                    try await device.provideTrustedName(tlv, app: "Solana")
                } catch let e as LedgerError where e.declined { throw e } catch {}
            }
            return try await device.signSolana(message, path: solanaPath)
        }
        guard try Curve25519.Signing.PublicKey(rawRepresentation: payer).isValidSignature(signature, for: message) else {
            throw LedgerError("The Ledger's signature isn't from \(wallet.solana): is it the Ledger you connected?")
        }
        var signed = wire
        signed.replaceSubrange(slot, with: signature)
        return signed
    }

    /// The first SPL token transfer in the message and whose account it pays, when the payee is one of `owners` (our
    /// own or an approved address): its associated account for the mint must be exactly the destination.
    static func tokenTransfer(_ m: SolanaMessage, accounts: [String], owners: [String]) -> (account: String, owner: String, mint: String)? {
        let programs = Set(SPL.tokenPrograms)
        for ix in m.instructions where ix.programIndex < accounts.count && programs.contains(accounts[ix.programIndex]) {
            // TransferChecked: source, mint, destination, owner.
            guard ix.data.first == 12, ix.accounts.count >= 4, ix.accounts[1] < accounts.count, ix.accounts[2] < accounts.count else { continue }
            let mint = accounts[ix.accounts[1]], destination = accounts[ix.accounts[2]]
            let program = accounts[ix.programIndex]
            if let owner = owners.first(where: { (try? SPL.associatedAccount(owner: $0, mint: mint, program: program)) == destination }) {
                return (destination, owner, mint)
            }
        }
        return nil
    }

    /// The same calldata rules as the signing process: known networks, no unlimited approvals, tokens only to us or
    /// to an approved address.
    public func signEVM(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                        to: String, data: Data, recipients: [String]) async throws -> Data {
        guard EVMRPC.signable.contains(chainId) else { throw ExecutionError("ihatecrypto doesn't sign for network \(chainId).") }
        let call = EVMCall.decode(data)
        if let refusal = call.refusal(sender: wallet.evm, chainId: chainId) ?? EVMCall.targetRefusal(to: to, data: data, sender: wallet.evm) {
            throw ExecutionError(refusal)
        }
        if let payee = call.payees(to: to, value: 0, chainId: chainId).first(where: { p in !(recipients + [wallet.evm]).contains { $0.lowercased() == p.lowercased() } }) {
            throw ExecutionError("Tokens or the right to spend them would go to an unapproved address \(payee).")
        }
        let tx = EVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFeePerGas: maxPriorityFee, maxFeePerGas: maxFee,
                                gasLimit: gasLimit, to: to, value: 0, data: data)
        let hash = try tx.signingHash()
        // A token transfer or approval shows «Send 25 USDC» / «Approve 2 USDC» when Ledger's descriptor for the token
        // comes first; without it the Ethereum app asks for blind signing.
        let token: Data? = switch call {
        case .transfer, .approve: try? await LedgerDescriptors.erc20(chainId: chainId, contract: to)
        default: nil
        }
        let raw = try await onDevice("Ethereum", call.summary(chainId: chainId, to: to, value: 0, multisig: Self.moved(chainId, to)), hash: "0x" + hash.hex) {
            if let token { try? await device.provideERC20(token) }
            return try await device.signEVMTransaction(try tx.unsignedPayload(), path: evmPath)
        }
        // The device's first byte is the parity for a typed transaction; recovering both settles it either way.
        for parity in [Int(raw.v & 1), Int(raw.v & 1) ^ 1] {
            let signature = EVMSignature(r: raw.r, s: raw.s, v: 27 + parity)
            if try EVMSigner.recover(digest: hash, signature: signature).lowercased() == wallet.evm.lowercased() {
                return try tx.signed(with: signature).raw
            }
        }
        throw LedgerError("The Ledger's signature isn't from \(wallet.evm): is it the Ledger you connected?")
    }

    /// Typed data in full, so the Ledger shows each field by name; by its two hashes on an app too old for that.
    /// The signature must recover to the Ledger's address.
    func typed(_ typed: EIP712.Typed, _ what: String) async throws -> EVMSignature {
        let parts = try typed.parts()
        let signature = try await onDevice("Ethereum", what, hash: "0x" + parts.message.hex) {
            do { return try await device.signTypedData(typed, path: evmPath) }
            catch let e as LedgerError where e.status == 0x6d00 || e.status == 0x6e00 {
                return try await device.signTypedDataHashes(parts, path: evmPath)
            } catch let e as LedgerError where e.status == 0x6a80 {
                throw LedgerError("The Ethereum app won't show this typed data: turn on «Raw messages» in its settings on the Ledger (it then shows every field), or «Blind signing».", status: 0x6a80)
            }
        }
        guard try EVMSigner.recover(digest: parts.digest, signature: signature).lowercased() == wallet.evm.lowercased() else {
            throw LedgerError("The Ledger's signature isn't from \(wallet.evm): is it the Ledger you connected?")
        }
        return signature
    }

    /// A move out of a Safe multisig, shown field by field (SafeTx); the same rules as the signing process's (Safe.refusal).
    public func signSafeMove(_ move: Safe.Move, recipients: [String]) async throws -> EVMSignature {
        if let why = Safe.refusal(move, approved: Set((recipients + [wallet.evm, move.safe]).map { $0.lowercased() })) { throw ExecutionError(why) }
        let signature = try await typed(move.typed, move.summary)
        Self.movedLock.withLock { _ = Self.movedSafes.insert("\(move.chainId):" + move.safe.lowercased()) }
        return signature
    }

    /// The multisigs a Ledger signed a move of since the app started: the transaction that carries one out is named a
    /// multisig's move only there, as in the signing process (EVMCall.summary's `multisig`).
    private static let movedLock = NSLock()
    nonisolated(unsafe) private static var movedSafes: Set<String> = []
    static func moved(_ chainId: UInt64, _ address: String) -> Bool { movedLock.withLock { movedSafes.contains("\(chainId):" + address.lowercased()) } }

    public func signHyperliquid(_ action: MsgPack, nonce: UInt64) async throws -> EVMSignature {
        let verdict = HLGuard.check(action, owner: wallet.evm, recipients: [])
        guard verdict.ok else { throw Self.refuse(verdict) }
        if let agent, HLSigner.isTrading(action), let signature = try await agent(action, nonce) { return signature }
        // A TWAP buys on for hours: only the Ledger's trading key can stop it with no one at the device.
        if HLAction.type(action) == "twapOrder", agent == nil {
            throw ExecutionError("A TWAP needs the Ledger's trading key on: without it, stopping the TWAP waits for the device's buttons. Nothing was signed.")
        }
        let what = HLAction.type(action) == "setReferrer" ? "ihatecrypto's referral code on Hyperliquid (4% off its fees)" : "a Hyperliquid order"
        return try await typed(try HLSigner.l1Typed(action, nonce: nonce, mainnet: true), what)
    }

    /// The one approval of a trading key for the Ledger's Hyperliquid account: the device shows the key's address,
    /// which the person compares with the one on the canvas. The key can trade but not withdraw.
    public func approveAgent(_ agent: String, name: String, nonce: UInt64) async throws -> (MsgPack, EVMSignature) {
        let (action, typed) = HLSigner.approveAgentTyped(agent: agent, name: name, nonce: nonce, mainnet: true)
        return (action, try await self.typed(typed, "let the trading key \(agent.prefix(6))…\(agent.suffix(4)) place orders for you on Hyperliquid, but it can't withdraw"))
    }

    public func signHyperliquidUser(_ action: MsgPack, recipients: [String]) async throws -> EVMSignature {
        let verdict = HLGuard.check(action, owner: wallet.evm, recipients: Set(recipients))
        guard verdict.ok else { throw Self.refuse(verdict) }
        let (type, fields) = try HLSigner.userAction(action)
        let what = type != "ApproveBuilderFee" ? "a Hyperliquid transfer"
            : HLAction.text(action, "maxFeeRate") == HLBuilder.revoke ? "taking back ihatecrypto's fee approval" : "ihatecrypto's \(HLBuilder.rate) fee on your Hyperliquid trades"
        return try await typed(HLSigner.userTyped(type, fields: fields, mainnet: true), what)
    }

    public func signRelayMapping(wallet w: String, depositor: String, id: Data, nonce: UInt64) async throws -> EVMSignature {
        guard w.lowercased() == wallet.evm.lowercased(), depositor.lowercased() == wallet.evm.lowercased() else {
            throw ExecutionError("The deposit mapping isn't for your Ledger: \(w), \(depositor).")
        }
        return try await typed(try HLSigner.relayNonceMappingTyped(wallet: w, depositor: depositor, id: id, nonce: nonce), "link a withdrawal to a Relay order")
    }

    /// The same rules as the signing process (Permit3009.refusal); the Ledger shows each field of the typed data.
    public func signReceiveAuthorization(_ permit: Permit3009) async throws -> EVMSignature {
        if let refusal = permit.refusal(owner: wallet.evm, now: UInt64(Date().timeIntervalSince1970)) { throw ExecutionError(refusal) }
        return try await typed(try permit.typed(), permit.summary)
    }

    public func signNearIntentDeposit(amount: UInt128, depositAddress: String, nonce: UInt64, blockHash: Data) async throws -> Data {
        throw ExecutionError("NEAR isn't signed on a Ledger in ihatecrypto yet: switch to one of ihatecrypto's own wallets for NEAR.")
    }
}

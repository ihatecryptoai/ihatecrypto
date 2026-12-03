import DeFiYields
import EVMChain
import ExecutionCore
import Foundation
import GuardJev
import HyperliquidSigning
import IhatecryptoCore
import JupiterSwap
import OneClickKit
import SignerAPI
import SwiftUI
import TradeExecution
@preconcurrency import UserNotifications
import WalletCore

/// The app's side of signing: every request goes to the signing process, which runs the guard itself.
/// Signatures waiting on the signer right now: while there are any, the running move's card asks for Touch ID.
@MainActor @Observable
final class SignerActivity {
    static let shared = SignerActivity()
    var waiting = 0
    /// What the Ledger waits for from the person now («Open the Solana app…», «Review … and approve»).
    var ledger: String?
    /// A signature waits on the person: Touch ID, the Mac's password or the Ledger's buttons.
    var atDevice: Bool { waiting > 0 || ledger != nil }
}

nonisolated struct XPCTradeSigner: TradeSigner {
    /// The automation wallet's id while a scheduled task runs on it (TaskRun): every signature is asked of it by id.
    var asWallet: String?

    private func send(_ request: SignerRequest) async throws -> SignerReply {
        // The card this signature belongs to goes with it: the signer refuses what goes past it (SignerCap).
        func wrapped(_ r: SignerRequest) -> SignerRequest {
            let held = SignerCap.current.map { SignerRequest.within(cap: $0, request: r) } ?? r
            return asWallet.map { .asWallet(id: $0, request: held) } ?? held
        }
        #if DEBUG_API
        let changed = Tamper.apply(request)
        let reply = try await SignerClient().send(wrapped(changed ?? request))
        return try Tamper.judged(reply, request: request, changed: changed != nil)
        #else
        return try await SignerClient().send(wrapped(request))
        #endif
    }

    /// Counts the signature while the signer has it: Touch ID or the password may be up, and the canvas says so.
    private static func signing<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        await MainActor.run { SignerActivity.shared.waiting += 1 }
        defer { Task { @MainActor in SignerActivity.shared.waiting -= 1 } }
        return try await body()
    }

    func signSolana(_ wire: Data, accounts: [String], recipients: [String], tokenOwners: [String: String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signSolana(wire: wire, accounts: accounts, recipients: recipients, tokenOwners: tokenOwners)) }
        guard reply.ok, let signed = reply.signedWire else { throw GuardStop(Self.reason(reply)) }
        return signed
    }

    func signHyperliquid(_ action: MsgPack, nonce: UInt64) async throws -> EVMSignature {
        let reply = try await Self.signing { try await send(.signHyperliquidL1(action: action, nonce: nonce, mainnet: true)) }
        guard reply.ok, let signature = reply.signature else { throw GuardStop(Self.reason(reply)) }
        return signature
    }

    func signHyperliquidUser(_ action: MsgPack, recipients: [String]) async throws -> EVMSignature {
        let reply = try await Self.signing { try await send(.signHyperliquidUser(action: action, mainnet: true, recipients: recipients)) }
        guard reply.ok, let signature = reply.signature else { throw GuardStop(Self.reason(reply)) }
        return signature
    }

    func registerRelayOrder(_ order: Data) async throws {
        let reply = try await Self.signing { try await send(.relayOrder(order: order)) }
        guard reply.ok else { throw GuardStop(Self.reason(reply)) }
    }

    func signRelayMapping(wallet: String, depositor: String, id: Data, nonce: UInt64) async throws -> EVMSignature {
        let reply = try await Self.signing { try await send(.signRelayNonceMapping(wallet: wallet, depositor: depositor, id: id, nonce: nonce)) }
        guard reply.ok, let signature = reply.signature else { throw GuardStop(Self.reason(reply)) }
        return signature
    }

    func signSolanaSponsored(_ wire: Data, accounts: [String], tokenOwners: [String: String], sponsor: String) async throws -> Data {
        let reply = try await Self.signing {
            try await send(.signSolana(wire: wire, accounts: accounts, recipients: [], tokenOwners: tokenOwners, sponsor: sponsor))
        }
        guard reply.ok, let signed = reply.signedWire else { throw GuardStop(Self.reason(reply)) }
        return signed
    }

    func signSponsoredTransfer(_ t: SponsoredTransfer, recipients: [String]) async throws -> Data {
        let reply = try await Self.signing {
            try await send(.signSponsoredTransfer(chainId: t.chainId, nonce: t.nonce, gasLimit: t.gasLimit, token: t.token, to: t.to, amount: t.amount,
                                                  recipients: recipients))
        }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signRelayMulticallPermit(_ m: RelayMulticallPermit) async throws -> [EVMSignature] {
        let reply = try await Self.signing {
            try await send(.signRelayMulticallPermit(chainId: m.chainId, token: m.token, value: m.value, validBefore: m.validBefore, relayer: m.relayer,
                                                     refundTo: m.refundTo, nftRecipient: m.nftRecipient, metadata: m.metadata,
                                                     calls: m.calls.map { SignerCall3(target: $0.target, allowFailure: $0.allowFailure, value: $0.value, data: $0.callData) }))
        }
        guard reply.ok, let signatures = reply.signatures, signatures.count == 2 else { throw GuardStop(Self.reason(reply)) }
        return signatures
    }

    func signReceiveAuthorization(_ p: Permit3009) async throws -> EVMSignature {
        let reply = try await Self.signing {
            try await send(.signReceiveAuthorization(chainId: p.chainId, token: p.token, to: p.to, value: p.value, validBefore: p.validBefore, nonce: p.nonce))
        }
        guard reply.ok, let signature = reply.signature else { throw GuardStop(Self.reason(reply)) }
        return signature
    }

    func signEVM(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                 to: String, data: Data, recipients: [String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signEVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFee: maxPriorityFee, maxFee: maxFee,
                                                                      gasLimit: gasLimit, to: to, value: 0, data: data, recipients: recipients)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    var signsBatches: Bool { true }

    func signEVMBatch(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                      calls: [Batch7702.Call], recipients: [String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signEVMBatch(chainId: chainId, nonce: nonce, maxPriorityFee: maxPriorityFee, maxFee: maxFee,
                                                                gasLimit: gasLimit, calls: calls.map { SignerCall(to: $0.to, data: $0.data) },
                                                                recipients: recipients)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signEVMPayable(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                        to: String, value: UInt64, data: Data, recipients: [String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signEVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFee: maxPriorityFee, maxFee: maxFee,
                                                                      gasLimit: gasLimit, to: to, value: value, data: data, recipients: recipients)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signEVMTransfer(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                         to: String, value: UInt64, recipients: [String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signEVMTransaction(chainId: chainId, nonce: nonce, maxPriorityFee: maxPriorityFee, maxFee: maxFee,
                                                                      gasLimit: gasLimit, to: to, value: value, data: Data(), recipients: recipients)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signNearIntentDeposit(amount: UInt128, depositAddress: String, nonce: UInt64, blockHash: Data) async throws -> Data {
        let reply = try await Self.signing { try await send(.signNearIntentDeposit(amount: "\(amount)", depositAddress: depositAddress, nonce: nonce, blockHash: blockHash)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signNearTransfer(amount: UInt128, receiver: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data {
        let reply = try await Self.signing { try await send(.signNearTransfer(amount: "\(amount)", receiver: receiver, recipients: recipients, nonce: nonce, blockHash: blockHash)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signBitcoin(coins: [BitcoinCoin], to: String, amount: UInt64?, feeRate: UInt64, recipients: [String]) async throws -> Data {
        let reply = try await Self.signing { try await send(.signBitcoin(coins: coins, to: to, amount: amount, feeRate: feeRate, recipients: recipients)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func bumpBitcoin(original: Data, coins: [BitcoinCoin], feeRate: UInt64) async throws -> Data {
        let reply = try await Self.signing { try await send(.bumpBitcoin(original: original, coins: coins, feeRate: feeRate)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    /// An x402 payment's EIP-3009 authorization, built and checked by the signer: the 65-byte signature.
    func signX402(chainId: UInt64, token: String, to: String, value: UInt64, validBefore: UInt64, nonce: Data, service: String) async throws -> Data {
        let reply = try await Self.signing { try await send(.signX402(chainId: chainId, token: token, to: to, value: value, validBefore: validBefore, nonce: nonce, service: service)) }
        guard reply.ok, let sig = reply.signatures?.first else { throw GuardStop(Self.reason(reply)) }
        // r ‖ s ‖ v: the 65 bytes x402 sends.
        return sig.r + sig.s + Data([UInt8(sig.v)])
    }

    /// An agent wallet's owner request (NEAR Intents' Agent API), signed by this wallet's NEAR key after the signer
    /// read and confirmed it: a NEP-413 signature, or a borsh SignedDelegateAction.
    func signAgentMessage(payload: Data) async throws -> Data {
        let reply = try await Self.signing { try await send(.signAgentMessage(payload: payload)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }
    func signAgentDelegate(payload: Data, nonce: UInt64, maxBlockHeight: UInt64, policy: Data?) async throws -> Data {
        let reply = try await Self.signing { try await send(.signAgentDelegate(payload: payload, nonce: nonce, maxBlockHeight: maxBlockHeight, policy: policy)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signNearDeleteAccount(beneficiary: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data {
        let reply = try await Self.signing { try await send(.signNearDeleteAccount(beneficiary: beneficiary, recipients: recipients, nonce: nonce, blockHash: blockHash)) }
        guard reply.ok, let raw = reply.signedRaw else { throw GuardStop(Self.reason(reply)) }
        return raw
    }

    func signSafeMove(_ move: Safe.Move, recipients: [String]) async throws -> EVMSignature {
        let reply = try await Self.signing { try await send(.signSafeMove(chainId: move.chainId, safe: move.safe, to: move.to, value: move.value,
                                                                         data: move.data, nonce: move.nonce, recipients: recipients)) }
        guard reply.ok, let signature = reply.signature else { throw GuardStop(Self.reason(reply)) }
        return signature
    }

    static func reason(_ reply: SignerReply) -> String {
        ([reply.error ?? "The signer refused."] + reply.problems).joined(separator: " ")
    }
}

extension Workspace {
    /// Balances and previews work with any addresses; signing needs the key in the signing process.
    var previewWallet: TradeWallet? {
        signerWallet ?? (AddressCheck.isSolana(solanaAddress) && AddressCheck.isEVM(hlAddress) ? TradeWallet(solana: solanaAddress, evm: hlAddress) : nil)
    }

    var planIsReady: Bool {
        // Built once: `blocks` works the whole plan out again on every read.
        let b = blocks
        return !b.isEmpty && b.allSatisfy { [.ready, .warning, .info].contains($0.status) }
    }

    /// Everything signed, written before it's sent (Journal.swift).
    var journalURL: URL { LocalStore.url("journal.jsonl") }

    /// The answer to «stop recurring buys»: `n` schedules of ihatecrypto's own were stopped.
    nonisolated static func schedulesStopped(_ n: Int, in language: String) -> String {
        n == 0 ? say("There were no scheduled purchases of ihatecrypto's own.", "Регулярных покупок самого ihatecrypto не было.",
                     "No había compras programadas del propio ihatecrypto.", in: language)
            : say("Scheduled purchases stopped (\(n)).", "Регулярные покупки остановлены (\(n)).", "Compras programadas detenidas (\(n)).", in: language)
    }

    func executor(_ wallet: TradeWallet) -> Executor {
        // A scheduled task on the automation wallet (Tasks.swift): its addresses, and the signer told which wallet signs.
        let automation = TaskRun.automation
        let wallet = automation.map { TradeWallet(solana: $0.solana ?? wallet.solana, evm: $0.evm ?? wallet.evm) } ?? wallet
        let signer: any TradeSigner = if let automation { XPCTradeSigner(asWallet: automation.id) }
            else if ledgerActive { ledgerSigner(wallet) } else { XPCTradeSigner() }
        let owes = automation != nil
        return Executor(wallet: wallet, signer: signer, journal: Journal(url: journalURL), askFee: !owes) { [weak self] text in
            Task { @MainActor in
                self?.reply(text, note: "execution")
                self?.runningAction?.lines.append(text)
                self?.journeyRead(text)
            }
        } swapped: { [weak self] from, to, spent, received in
            // Bought with USDC: its cost; sold for USDC: that share of the cost goes. Other swaps (SOL ⇄ JitoSOL) have no dollar side.
            Task { @MainActor in
                if from == .usdc { self?.costBasis[to.mint, default: CostBasis()].bought(received, for: spent) }
                if to == .usdc { self?.costBasis[from.mint]?.sold(spent) }
                // A task's buy on the automation wallet goes on to the wallet that's on after the run (sendBoughtToMain).
                if owes {
                    self?.owe("solana:\(to.mint == CostBasis.wsol ? "SOL" : to.mint)", received)
                    self?.owe("solana:\(from.mint == CostBasis.wsol ? "SOL" : from.mint)", -spent)
                }
            }
        } traded: { [weak self] key, tokens, dollars in
            // A buy through ihatecrypto on an EVM network: its cost, kept like the Solana swaps'.
            Task { @MainActor in
                if tokens > 0 { self?.costBasis[key, default: CostBasis()].bought(tokens, for: dollars) } else { self?.costBasis[key]?.sold(-tokens) }
                if owes { self?.owe(key, tokens) }
            }
        }
    }

    /// The plan in a few plain lines for Jev: it judged short summaries reliably and long block text poorly.
    var planLines: [String] {
        let intent = resolved.intent
        let e = evaluation
        var out = ["\(intent.side == .long ? "Long" : "Short") \(intent.asset) on Hyperliquid, leverage \(Fmt.num(intent.leverage ?? 1))×."]
        if let s = e.sizing {
            out.append("Size \(Fmt.num(s.size, maxFraction: 6)) \(intent.asset) at ≈ \(Fmt.price(s.entry)), notional \(Fmt.usd(s.notional)), margin \(Fmt.usd(s.margin)).")
            out.append("Stop \(Fmt.pct(intent.stopPct ?? 0)) → \(Fmt.price(s.stopPrice)), loss ≈ \(Fmt.usd(s.lossAtStopUSD)) (risk \(Fmt.usd(intent.riskUSD ?? 0))).")
            if let t = s.takePrice { out.append("Take-profit \(Fmt.pct(intent.takePct ?? 0)) → \(Fmt.price(t)), profit ≈ \(Fmt.usd(s.profitAtTakeUSD ?? 0)).") }
            // Without it the check read a TWAP's risk (parts may fill 3% worse) against a single fill at today's price and
            // doubted it, holding Sign (live run 2026-11-05).
            if let minutes = intent.twapMinutes {
                out.append("Entry: a TWAP over \(TradeIntent.duration(minutes)) on Hyperliquid, parts at the market every 30 s or more, each within 3% of the price. "
                           + "The risk and the size count every part filling 3% worse than now, so from today's price the stop loses less than the risk.")
            }
            if let t = intent.trailingPct {
                out.append(intent.entryPx == nil
                    ? "Trailing stop \(Fmt.pct(t)) behind the best price, held by Hyperliquid itself (reduce-only, the whole position), beside the fixed stop."
                    : "Trailing stop \(Fmt.pct(t)) behind the best price, moved by ihatecrypto once the limit fills, while the app is open.")
            }
        }
        // Tied to a price alert, the plan waits for it: without this line the check reads «long below 117.44» against
        // today's entry and cries mismatch.
        if let a = planAlert {
            out.append("It waits for a price alert: when \(intent.asset) \(a.above ? "rises" : "falls") to \(Fmt.price(a.price)), the plan comes to the user to "
                       + "confirm and enters at the market price then (≈ \(Fmt.price(a.price))); the entry above is today's price, for sizing.")
        }
        if !resolved.notes.isEmpty { out.append("The user asked to fill in the rest by the rules: " + resolved.notes.joined(separator: " ")) }
        // From where the card says: Solana, or the EVM network that holds it when Solana is short.
        let hlFee = "Hyperliquid's \(Fmt.num(RiskCalc.takerFee * 100, maxFraction: 3))%"
        out.append(intent.twapMinutes == nil
            ? "Fees on each side: \(hlFee) and ihatecrypto's \(HLBuilder.rate) (the user approves it once, on the first trade)."
            : "Fees: the TWAP's parts pay \(hlFee) only, no ihatecrypto fee on them. The exit pays \(hlFee) and ihatecrypto's \(HLBuilder.rate).")
        if let a = intent.amountUSDC { out.append("Move \(Fmt.num(a)) USDC from \(fundingNet?.name ?? "Solana") to Hyperliquid.") }
        else if let q = quote { out.append("Bridge \(q.provider): \(Fmt.num(q.amountIn)) USDC from \(fundingNet?.name ?? "Solana") to Hyperliquid.") }
        return out
    }

    /// The second check of the plan runs beside the chat: the reply shows at once, the check's card fills in a few
    /// seconds later, and Execute waits for it (prepareExecution).
    func startPlanReview() {
        let previous = planReviewTask
        planReviewTask = Task { await previous?.value; await reviewPlan() }
    }

    func editExecuted(from before: TradeIntent, to next: TradeIntent, confirm: Bool = false) async -> Bool {
        guard let p = positions.first(where: { $0.coin == before.asset }) else { return false }
        var same = next
        same.stopPct = before.stopPct; same.takePct = before.takePct; same.takeR = before.takeR
        guard same == before, next != before else { return false }
        let long = p.size > 0
        let dir: Decimal = long ? 1 : -1
        let resolvedNext = Plan.resolve(next, market: market, equity: equity, policy: policy).intent
        var moves: [PositionCommand] = []
        var overLimit = ""
        if let stopPct = resolvedNext.stopPct, stopPct != before.stopPct {
            let stop = p.entry * (1 - dir * stopPct / 100)
            // A wider stop may not break the per-trade limit. A hedge's stop loses what the coins it covers gain.
            let loss = abs(p.entry - stop) * abs(p.size) + abs(p.size) * (p.entry + stop) * RiskCalc.tradeFee
            if !before.isHedge, let equity, equity > 0, loss / equity * 100 > policy.maxRiskPct {
                let said = "A \(Fmt.pct(stopPct)) stop means −\(Fmt.usd(loss)), \(Fmt.pct((loss / equity * 100).rounded(1, .plain))) of capital. The rule: at most \(Fmt.pct(policy.maxRiskPct))."
                if policy.limitMode == .block { reply(said + " Stop not moved."); return true }
                // «Ask me» and «Just warn»: the move goes, its card says the loss first.
                overLimit = " " + said
            }
            moves.append(.stopTo(stop))
        }
        if let takePct = resolvedNext.takePct, takePct != before.takePct {
            moves.append(.takeTo(p.entry * (1 + dir * takePct / 100)))
        }
        // «Ask me» over the limit waits on a card even on the no-model path.
        if confirm || (policy.limitMode == .ask && !overLimit.isEmpty), !moves.isEmpty {
            let what = moves.map { "\(Self.describe($0))" }.joined(separator: ", ")
            pendingAction = .orders(moves, coin: p.coin, intent: next)
            pendingText = "\(IntentParser.pretty(p.coin)): \(what)"
            reply(say("\(IntentParser.pretty(p.coin)): \(what).\(overLimit) Press Confirm to move the orders.",
                      "\(IntentParser.pretty(p.coin)): \(what).\(overLimit) Нажми Confirm, чтобы переставить ордера."))
            return true
        }
        for move in moves { await manage(move, coin: p.coin) }
        if !overLimit.isEmpty { reply(String(overLimit.dropFirst())) }
        intent = next
        executed = next
        return true
    }

    /// «withdraw to Solana», «put 1 USDC in the vault», «take it out of the vault».
    /// `confirmed`: the user said «do it» after the allocation plan.
    func move(_ command: WalletCommand, confirmed: Bool = false) async {
        guard let wallet = signerWallet else {
            reply("Transfers work in the app once the key is in secure storage.")
            return
        }
        // Again at Confirm: a card parked on a canvas may come back after its module was switched off.
        if let off = moduleRefusal(command) { reply(off); return }
        if case .yields(let asset) = command {
            // Read-only: the rates are drawn on the canvas, Aave on Base among them (Agent.swift), in one assignment.
            yieldOptions = await loadYields(asset)
            reply(yieldOptions?.isEmpty == false ? say("Rates are on the canvas — the bigger the bubble, the higher the rate.", "Ставки на холсте — чем больше пузырь, тем выше ставка.",
                                                       "Las tasas están en el lienzo: cuanto más grande la burbuja, más alta la tasa.")
                                                 : say("Yield sources didn't respond right now.", "Источники ставок сейчас не ответили."), note: "DeFi")
            return
        }
        // The route as confirmed, before any balance moves: the canvas keeps it with the outcome and the time. A spread
        // has no route of its own: its drawn plan is the route, or after Confirm the canvas kept only «Done».
        let confirmedRoute: MoveRoute? = if case .allocate = command, let a = allocationPreview {
            MoveRoute(title: readable(Self.canvasTitle(command)), footer: "", steps: allocationBubbles(a))
        } else {
            route(command)
        }
        // Only a money move owns the board, and only a call that found nothing running owns `executing`: a schedule or a
        // preview finishing while a move runs must not take its board away, end its signing session or start a chain's
        // next step (continueTask).
        let ownsBoard = movesMoney(command, confirmed: confirmed)
        let ownsExecuting: Bool = switch command {
        case .schedule, .stopSchedules: false
        default: !executing
        }
        /// `unknown`: sent, but no outcome came — it may have gone through, so no «Try again».
        func finish(_ ok: Bool, unknown: Bool = false) {
            guard ownsBoard else { return }
            // The steps as the run left them: a paid request's last card says «answered», not «the answer comes here».
            let steps = runningAction?.steps ?? confirmedRoute?.steps ?? []
            // A chain going on keeps this board until its next step's takes its place (runSteps): dropped here, the
            // canvas showed this move alone, its steps after it gone, while the balances reloaded.
            if ok, !chainSteps().isEmpty {
                runningAction?.lines.append(say("Done — the next step follows", "Готово — дальше следующий шаг", "Hecho: sigue el siguiente paso"))
            } else {
                runningAction = nil
            }
            finishedAction = (confirmedRoute?.title ?? readable(Self.canvasTitle(command)), CanvasOutcome(at: Date(), ok: ok, unknown: unknown ? true : nil), steps)
            journey = journey?.ended(ok: ok, unknown: unknown)
            retryCommand = ok || unknown ? nil : (canvasID, command)
            // The outcome board comes from the saved canvas: save now, not after the balance refresh that follows,
            // or the canvas stays blank for those seconds.
            saveCanvas()
            notify(.moves, confirmedRoute?.title ?? readable(Self.canvasTitle(command)),
                   ok ? say("Done — checked, signed and confirmed.", "Готово — проверено, подписано и подтверждено сетью.")
                      : unknown ? say("Sent, status unknown — check the links in the chat before doing it again.", "Отправлено, статус неизвестен — проверь ссылки в чате, прежде чем повторять.")
                      : say("It didn’t go through. The chat says why.", "Не прошло. Причина в чате."), record: false, failed: !ok)
        }
        if ownsBoard {
            withAnimation(StudioView.spring) {
                runningAction = (confirmedRoute?.title ?? readable(Self.canvasTitle(command)), confirmedRoute?.steps ?? [], [], Date())
            }
            // N5: a move through NEAR Intents shows its way in the chat's field while it runs (carryOut runs it after
            // Confirm without `confirmed`, which only a spread's two steps use). A chain's next step that isn't one
            // leaves the last journey as it ended, until the next message.
            if let j = IntentsJourney(self, command) { journey = j }
        }
        if ownsExecuting { executing = true }
        // The board first: `executing` going false starts a chain's next step (continueTask), which lays its own board.
        defer {
            if ownsBoard { runningAction = nil }
            // A path that left without finish(): no journey is left running in the field.
            if ownsBoard, journey?.endedAt == nil { journey = nil }
            if ownsExecuting { executing = false }
        }
        let started = Date()
        do {
            let e = executor(wallet)
            switch command {
            case .withdrawToSolana(let usdc): _ = try await e.withdrawToSolana(usdc: usdc)
            case .lendDeposit(let symbol, let amount): _ = try await e.lend(symbol, amount: amount, deposit: true)
            case .lendWithdraw(let symbol, let amount): _ = try await e.lend(symbol, amount: amount, deposit: false)
            case .kamino(let deposit, let symbol, let amount): _ = try await e.kamino(symbol, amount: amount, deposit: deposit)
            case .stake(let sol): _ = try await e.convert(from: SpotAsset.all[0], to: .jitoSOL, amount: sol)
            case .unstake(let jito): _ = try await e.convert(from: .jitoSOL, to: SpotAsset.all[0], amount: jito)
            case .yields: break   // drawn on the canvas above
            case .hlp(let deposit, let amount): _ = try await e.hlp(deposit: deposit, amount: amount)
            case .buyNear(let usdc):
                // The NEAR address comes from the signer alone; the first time it unlocks the seed to derive it.
                guard let account = try await SignerClient().send(.nearAddress).nearAddress else { throw ExecutionError("The signer has no NEAR address.") }
                nearAddress = account
                reply(try await e.buyNear(usdc: usdc ?? 0, account: account), note: "NEAR Intents · 1Click")
                await loadNearCost()   // what it cost, for the NEAR chart's P/L
            case .sellNear(let amount, let to):
                guard let account = try await SignerClient().send(.nearAddress).nearAddress else { throw ExecutionError("The signer has no NEAR address.") }
                let net = try to.map { place in
                    guard let n = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't pay USDC on \(place).") }
                    return n
                }
                reply(try await e.sellNear(amount: amount, account: account, to: net), note: "NEAR Intents · 1Click")
                await loadNearCost()
            case .buyBitcoin(let usdc):
                reply(try await e.buyBitcoin(usdc: usdc ?? 0, address: try await ownBitcoinAddress()), note: "NEAR Intents · Bitcoin")
            case .sellBitcoin(let amount):
                _ = try await ownBitcoinAddress()
                reply(try await e.sellBitcoin(amount: amount, from: bitcoinPlaces), note: "NEAR Intents · Bitcoin")
                await loadBitcoin()
            case .receiveBitcoin: break   // no card: the address goes on the canvas (prepareReceiveBitcoin)
            case .sendBitcoin(let name, let amount):
                // What the card drew is what's spent: short of bitcoin now, the move stops — it never turns into USDC.
                guard let entry = savedEntry(name, network: "bitcoin"), entry.network == .bitcoin else { throw ExecutionError("There’s no Bitcoin address “\(name)” in Addresses.") }
                try requireConfirmed(entry)
                _ = try await ownBitcoinAddress()
                reply(try await e.sendBitcoin(amount, to: entry.address, from: bitcoinPlaces, label: entry.name), note: "Bitcoin")
                markSent(entry)
                await loadBitcoin()
            case .bumpBitcoin(let id, let rate):
                // Fixed when the card was drawn (handleWallet): never another send, or another rate, than it showed.
                guard let txid = id, let rate else { throw ExecutionError("No bitcoin send of yours that can be sped up is waiting. Nothing was signed.") }
                _ = try await ownBitcoinAddress()
                reply(try await e.bumpBitcoin(txid, rate: rate, from: bitcoinPlaces), note: "Bitcoin")
                await loadBitcoin()
            case .sendNear(let name, let amount):
                guard let entry = savedAddress(name, on: .near) else { throw ExecutionError("There’s no NEAR address “\(name)” in Addresses.") }
                try requireConfirmed(entry)
                guard let account = try await SignerClient().send(.nearAddress).nearAddress else { throw ExecutionError("The signer has no NEAR address.") }
                reply(try await e.sendNear(amount, to: entry.address, account: account, label: entry.name), note: "NEAR")
                markSent(entry)
            case .closeNear(let name):
                guard let entry = savedAddress(name, on: .near) else { throw ExecutionError("There’s no NEAR address “\(name)” in Addresses.") }
                try requireConfirmed(entry)
                guard let account = try await SignerClient().send(.nearAddress).nearAddress else { throw ExecutionError("The signer has no NEAR address.") }
                reply(try await e.closeNear(into: entry.address, account: account, label: entry.name), note: "NEAR")
                markSent(entry)
            case .sendSol(let name, let amount):
                guard let entry = savedAddress(name, on: .solana) else { throw ExecutionError("There’s no Solana address “\(name)” in Addresses.") }
                try requireConfirmed(entry)
                reply(try await e.sendSOL(amount, to: entry.address, label: entry.name), note: "Solana")
                markSent(entry)
            case .sendToken(let name, let token, let amount?, let network) where (try? acrossRecipient(name, token: token, network: network)) != nil:
                guard let r = try acrossRecipient(name, token: token, network: network) else { break }
                reply(try await e.sendAcross(r.symbol, amount: amount, network: r.entry.network.rawValue, to: r.address, label: r.entry.name),
                      note: "NEAR Intents · \(r.entry.network.title)")
                markSent(r.entry)
            case .agentCreate(let daily): reply(try await agentCreate(dailyUSD: daily), note: "NEAR Intents · Agent API")
            case .agentFund(let usdc): reply(try await agentFund(usdc), note: "NEAR Intents · Agent API")
            case .agentSend(let usdc, let name): reply(try await agentSend(usdc, to: name), note: "NEAR Intents · Agent API")
            case .agentFreeze(let on): reply(try await agentFreeze(on), note: "NEAR Intents · Agent API")
            case .sendPrivately(let name, let token, let amount, let network):
                let r = try privateRecipient(name, token: token, network: network)
                reply(try await e.sendAcross(r.symbol, amount: amount, network: r.network, to: r.address, label: r.entry.name, confidential: true),
                      note: "NEAR Intents · private · \(WalletCommand.placeName(r.network))")
                markSent(r.entry)
            case .sendToken(let name, let token, let amount, let network):
                let (entry, net) = try tokenRecipient(name, network: network)
                reply(try await e.sendToken(token, amount: amount, on: net, to: entry.address, label: entry.name),
                      note: AddressCheck.Network(rawValue: net)?.title ?? net)
                markSent(entry)
            case .aave(let deposit, let amount, let network):
                guard let m = AaveV3.markets.first(where: { $0.chain == network }) else {
                    throw ExecutionError("ihatecrypto uses Aave on Base, Arbitrum, Polygon and Ethereum, not on \(WalletCommand.placeName(network)).")
                }
                reply(try await e.aave(deposit: deposit, usdc: amount, market: m), note: m.place)
            case .morpho(let deposit, let amount, let network):
                guard let v = MorphoVault.vaults.first(where: { $0.chain == network }) else {
                    throw ExecutionError("ihatecrypto uses Morpho on Base, Arbitrum and Ethereum, not on \(WalletCommand.placeName(network)).")
                }
                reply(try await e.morpho(deposit: deposit, usdc: amount, vault: v), note: v.place)
            case .baseToSolana(let amount): reply(try await e.baseToSolana(usdc: amount), note: "Relay · Base → Solana")
            case .arbitrumToSolana(let amount): reply(try await e.evmToSolana(.arbitrum, usdc: amount), note: "Relay · Arbitrum → Solana")
            case .evmToSolana(let network, let amount):
                guard let net = EVMNetwork.named(network) else { throw ExecutionError("ihatecrypto doesn't move money on \(network).") }
                reply(try await e.evmToSolana(net, usdc: amount), note: "Relay · \(net.name) → Solana")
            case .buyStock(let symbol, let usdc):
                reply(try await e.buyStock(symbol, usdc: usdc ?? 0), note: "Robinhood Chain · Uniswap")
                // A token bought by its contract shows among the favorites, with what the wallet holds of it.
                if !symbol.hasPrefix("0x") { rememberStock(symbol) }
                else if favoriteTokens.contains(where: { $0.address.lowercased() == symbol.lowercased() }) { await loadRobinhood() }
                else { await tokenCommand(.favorite(address: symbol, chain: "robinhood")); await loadRobinhood() }
            case .sellStock(let symbol, let amount): reply(try await e.sellStock(symbol, amount: amount), note: "Robinhood Chain · Uniswap")
            case .buyOn(let place, let token, let usdc, let from):
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't swap on \(place).") }
                // The way picked on the route's step, for this move only.
                let prefer = routeWays.removeValue(forKey: Self.wayKey(place, token))
                reply(try await e.buyOn(net, token, usdc: usdc ?? 0, prefer: prefer, from: from, shown: shownWay(command, prefer: prefer)), note: "\(net.name) · \(prefer == "relay" ? "Relay" : prefer == "bridge" ? "Relay + exchange" : "the best way")")
            case .sellOn(let place, let token, let amount, let keep):
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't swap on \(place).") }
                let prefer = routeWays.removeValue(forKey: Self.wayKey(place, token))
                reply(try await e.sellOn(net, token, amount: amount, prefer: prefer, keep: keep, shown: shownWay(command, prefer: prefer)), note: "\(net.name) · \(prefer == "relay" ? "Relay" : prefer == "bridge" ? "exchange + Relay" : "the best way")")
            case .hlSpotBuy(let symbol, let usdc): reply(try await e.hlSpot(buy: true, symbol: symbol, usdc: usdc, amount: nil), note: "Hyperliquid · spot")
            case .hlSpotSell(let symbol, let amount): reply(try await e.hlSpot(buy: false, symbol: symbol, usdc: nil, amount: amount), note: "Hyperliquid · spot")
            case .showApprovals: detail = "approvals"   // shown without a card (Canvases: before the card)
            case .revokeApproval(let place, let token, let spender, let permit2):
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't revoke on \(place).") }
                reply(try await e.revokeApproval(net, token: token, spender: spender, permit2: permit2), note: "\(net.name) · approvals")
                approvalsChanged += 1
            case .sweepDust(let under): reply(try await e.sweepDust(dustTokens(under: under)), note: "Uniswap · dust into USDC")
            case .swapOn("solana", let from, let to, let amount):
                guard let a = await solanaAsset(from, note: nil), let b = await solanaAsset(to, note: nil) else {
                    throw ExecutionError("Jupiter couldn't name both tokens of this swap. Nothing was signed.")
                }
                let shown = jupiterShown.flatMap { $0.command == command ? $0.out : nil }
                reply(try await e.convert(from: a, to: b, amount: amount, shown: shown), note: "Solana · Jupiter")
            case .swapOn("near", let from, let to, let amount):
                guard let account = try await SignerClient().send(.nearAddress).nearAddress else { throw ExecutionError("The signer has no NEAR address.") }
                nearAddress = account
                reply(try await e.intentSwap(from, on: "near", for: to, on: "near", amount: amount, near: account), note: "NEAR Intents · 1Click")
            case .swapOn("hyperliquid", let from, let to, let amount):
                reply(try await e.hlSpotSwap(from: from, to: to, amount: amount), note: "Hyperliquid · spot")
            case .swapOn(let place, let from, let to, let amount):
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't swap on \(place).") }
                reply(try await e.swapOn(net, from: from, to: to, amount: amount), note: "\(net.name) · Uniswap")
            case .intents(let from, let to, let amount):
                // What the card showed landing holds the move (a step of a chain had no card of its own: its quote does).
                let shown = swapQuote.flatMap { $0.command == command ? $0.ways.first?.worth : nil }
                reply(try await e.intentsBridge(from: from, to: to, usdc: amount, shown: shown),
                      note: "NEAR Intents · \(WalletCommand.placeName(from)) → \(WalletCommand.placeName(to))")
            case .cctp(let from, let to, let amount):
                guard let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) else { throw ExecutionError("Circle's CCTP moves USDC between Ethereum, Arbitrum, Base and Polygon.") }
                reply(try await e.cctpBridge(from: a, to: b, usdc: amount), note: "Circle's CCTP · \(a.name) → \(b.name)")
            case .usdt(let from, let to, let amount, let layerZero):
                guard let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) else { throw ExecutionError("ihatecrypto doesn't move USDT between \(from) and \(to).") }
                reply(try await e.usdtMove(from: a, to: b, usdt: amount, layerZero: layerZero), note: "\(layerZero ? "USDT0 · LayerZero" : "Relay") · \(a.name) → \(b.name)")
            case .aaveBorrow(let x, let net), .aaveRepay(let x, let net), .aaveCollateral(let x, let net):
                guard let m = AaveV3.markets.first(where: { $0.chain == net }) else {
                    throw ExecutionError("ihatecrypto uses Aave on Base, Arbitrum, Polygon and Ethereum, not on \(WalletCommand.placeName(net)).")
                }
                switch command {
                case .aaveBorrow: reply(try await e.aaveBorrow(m, usdc: x ?? 0), note: "\(m.place) · borrow")
                case .aaveRepay: reply(try await e.aaveRepay(m, usdc: x), note: "\(m.place) · repay")
                default: reply(try await e.aaveSupplyETH(m, eth: x ?? 0), note: "\(m.place) · collateral")
                }
            case .kaminoBorrow(let x, let stock, let adding): reply(try await e.kaminoBorrow(usdc: x ?? 0, against: stock, adding: adding), note: "Kamino · borrow")
            case .kaminoRepay(let x, let against): reply(try await e.kaminoRepay(usdc: x, against: against), note: "Kamino · repay")
            case .receiveAcross: break   // no card: the deposit address goes on the canvas (prepareReceiveAcross)
            case .crossSwap(let a, let from, let b, let to, let amount):
                // NEAR's side: the wallet's NEAR account, which only the signer derives.
                var near = nearAddress
                if from == "near" || to == "near" {
                    near = try await SignerClient().send(.nearAddress).nearAddress
                    nearAddress = near
                }
                reply(try await e.crossSwap(a, on: from, for: b, on: to, amount: amount, near: near),
                      note: "Relay · \(WalletCommand.placeName(from)) → \(WalletCommand.placeName(to))")
            case .swapPrivately(let a, let from, let b, let to, let amount):
                var near = nearAddress
                if from == "near" || to == "near" {
                    near = try await SignerClient().send(.nearAddress).nearAddress
                    nearAddress = near
                }
                reply(try await e.intentSwap(a, on: from, for: b, on: to, amount: amount, near: near, confidential: true),
                      note: "NEAR Intents · private · \(WalletCommand.placeName(from)) → \(WalletCommand.placeName(to))")
            case .limitOrder(let sell, let coin, let on, let price, let amount, let usdcOn, let days):
                var near = nearAddress
                if on == "near" || usdcOn == "near" {
                    near = try await SignerClient().send(.nearAddress).nearAddress
                    nearAddress = near
                }
                reply(try await e.limitOrder(sell: sell, coin: coin, on: on, price: price, amount: amount, usdcOn: usdcOn, days: days, near: near),
                      note: "NEAR Intents · limit order · private")
                limitOrderList = await ownLimitOrders(e).flatMap { $0.isEmpty ? nil : $0 }
                limitFollowed = nil   // a failed read here: the loop reads them again
            case .jupiterLimit(let sell, let asset, let price, let amount, let days):
                reply(try await e.jupiterLimitOrder(sell: sell, asset: asset, price: price, amount: amount, days: days), note: "Jupiter · limit order · on Solana")
                limitOrderList = await ownLimitOrders(e).flatMap { $0.isEmpty ? nil : $0 }
            case .limitOrders:
                let list = await ownLimitOrders(e) ?? []
                limitOrderList = list.isEmpty ? nil : list
                reply(Self.limitListWords(list).map { say($0.en, $0.ru) } ?? say("No open limit orders.", "Открытых лимитных ордеров нет."))
                return
            case .limitCancel(let coin):
                reply(try await cancelLimits(coin, e), note: "limit orders")
                limitOrderList = await ownLimitOrders(e).flatMap { $0.isEmpty ? nil : $0 }
                limitFollowed = nil
            case .robinhoodToSolana(let amount): reply(try await e.evmToSolana(.robinhood, usdc: amount), note: "Relay · Robinhood → Solana")
            case .solanaTo("hyperliquid", let amount):
                reply(try await e.solanaToHyperliquid(usdc: amount ?? 0), note: "Relay · Solana → Hyperliquid")
            case .solanaTo(let place, let amount):
                // Never a guess: a network the app doesn't know gets nothing.
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't move money to \(place).") }
                reply(try await e.solanaToEVM(net, usdc: amount ?? 0), note: "Relay · Solana → \(net.name)")
            case .sendTo(let name, let amount, let net): prepareTransfer(amount, to: name, network: net)
            case .pay:
                let via = payment?.x402 != nil ? "x402 · Base" : payment?.challenge?.near != nil ? "MPP · NEAR Intents" : "MPP · Tempo"
                reply(try await pay(command, e), note: via)
            case .contractCall(let c): reply(try await runContractCall(command, e), note: "\(WalletCommand.placeName(c.network)) · contract call")
            case .multisigCreate: reply(try await runMultisigCreate(e), note: "Safe · multisig")
            case .multisigSend: reply(try await runMultisigSend(command, e), note: "Safe · multisig")
            case .multisigShow: showMultisig(note: nil)
            case .gas(let place, let usd):
                guard let net = EVMNetwork.named(place) else { throw ExecutionError("ihatecrypto doesn't top up gas on \(place).") }
                reply(try await e.topUpGas(net, usd: usd ?? 1), note: "Gas · \(net.name)")
            case .bridge(let from, let to, let amount):
                let hyperliquid = to == "hyperliquid", b = EVMNetwork.named(to)
                guard let a = EVMNetwork.named(from), hyperliquid || b != nil else {
                    throw ExecutionError("ihatecrypto doesn't move money between \(from) and \(to).")
                }
                reply(try await e.bridge(a, to: b, hyperliquid: hyperliquid, usdc: amount), note: "Relay · \(a.name) → \(b?.name ?? "Hyperliquid")")
            case .claimRewards:
                reply(try await e.claimRewards(), note: "Merkl")
                rewards = nil
            case .sweepRewards(let min, let into):
                reply(try await e.sweepRewards(minUSD: min, into: into), note: "Merkl · Uniswap")
                rewards = nil
            case .receive: showReceive = true
            case .allocate(let symbol, let share, let limit, let without, let from):
                // Two steps: the plan first, the deposits only after «do it».
                let (_, ready, preview) = try await e.allocate(symbol, maxShare: share ?? 50, limit: limit, without: without, from: from, execute: confirmed)
                pendingAllocation = ready ? command : nil
                // Nothing free: said in words, without a «0 USDC → 0 places» plan that read as if it would do something.
                allocationPreview = confirmed || preview.free == 0 ? nil : preview
                // A scheduled run that spreads nothing stays quiet (runDueTask), with a grey mark: every day's «see the
                // canvas» led to a canvas already gone (the owner, 2026-10-16: «было 3 раза и ничего не произошло»).
                if !confirmed, !ready { checkQuiet = true }
                if !confirmed, preview.free == 0 {
                    let wallet = (TaskRun.automation ?? activeWallet).map { "«\($0.label)»" } ?? say("your wallet", "твоём кошельке", "tu billetera")
                    reply(say("Nothing to spread: no free \(preview.asset) on \(wallet). What’s deposited keeps earning.",
                              "Нечего раскладывать: на \(wallet) нет свободных \(preview.asset). Что уже в депозитах, продолжает приносить.",
                              "Nada que repartir: no hay \(preview.asset) libres en \(wallet). Lo depositado sigue rindiendo."), note: "DeFi")
                } else if !confirmed {
                    let other = share.map { $0 == 70 ? 50 : 70 } ?? 70
                    reply(ready ? say("The plan is on the canvas. Sign it, ask about it, or ask for another limit, e.g. “max \(other)% per protocol”.",
                                      "План на холсте. Подпиши, спроси о нём или попроси другой лимит, например «не больше \(other)% в один протокол».",
                                      "El plan está en el lienzo. Fírmalo, pregunta por él o pide otro límite, por ejemplo «máximo \(other)% por protocolo».")
                                : say("Nowhere to put it now — see the canvas.", "Сейчас некуда положить — смотри холст.", "Ahora no hay dónde ponerlo: mira el lienzo."), note: "DeFi")
                }
            case .rebalance(let share):
                // Like «spread»: the plan first, the moves only after «do it».
                let (_, ready, plan) = try await e.rebalance(maxShare: share ?? 50, execute: confirmed)
                pendingAllocation = ready ? command : nil
                if canvasID == nil { saveCanvas() }   // a new canvas gets its id on its first save: the card belongs to it
                rebalancePlan = confirmed ? nil : (canvasID, plan, share ?? 50)
                if !confirmed {
                    let other = share.map { $0 == 70 ? 50 : 70 } ?? 70
                    reply(ready ? say("The moves are on the canvas with their math. Sign them, ask about them, or ask for another limit, e.g. “rebalance, max \(other)% per protocol”.",
                                      "Переводы на холсте с расчётом. Подпиши, спроси о них или попроси другой лимит, например «перебалансируй, не больше \(other)% в протокол».")
                                : plan.moves.isEmpty && plan.skipped.isEmpty && plan.notes.first?.hasPrefix("Nothing is deposited") == true
                                    ? say("Nothing is deposited yet: «spread USDC across the best rates» puts free USDC to work.",
                                          "Депозитов пока нет: «разложи USDC по лучшим ставкам» пустит свободные USDC в работу.",
                                          "Aún no hay depósitos: «reparte USDC en las mejores tasas» pone a trabajar los USDC libres.")
                                    : say("Nothing worth moving now — the reasons are on the canvas.", "Сейчас нечего перекладывать — причины на холсте.",
                                          "Ahora no vale la pena mover nada: los motivos están en el lienzo."), note: "DeFi")
                }
            case .schedule(let asset, let usdc, let days):
                // A schedule buys later with nobody at the window: never set up from the debug API (its runs would sign
                // outside its marker), and never «every 0 days», which would spin forever finding the next date.
                if SignerClient.untrusted, activeWallet?.isTest != true {
                    reply(say("Recurring buys can’t be set up from the debug API: type it in the window yourself.",
                              "Регулярные покупки нельзя завести из отладочного API: напиши это в окне сам."), note: "debug API")
                    return
                }
                guard days > 0 else { reply(say("A recurring buy needs at least a day between buys.", "Между регулярными покупками нужен хотя бы день.")); return }
                // The per-purchase rule applies to each run; a schedule adds up, so it is shown per month too.
                // The first buy is a card like any other and waits for Confirm: a schedule set up from the chat never signs
                // at once by itself. Only that Confirm turns the schedule on (firstBuyOf); its own runs start one period later.
                var schedule = Schedule(symbol: asset.symbol, usdc: usdc, days: days, next: Date())
                schedule.advance()
                let monthly = usdc * Decimal(30) / Decimal(days)
                let every = days == 1 ? say("daily", "каждый день") : days == 7 ? say("weekly", "каждую неделю") : say("every \(ScheduleCanvas.period(days))", "раз в \(ScheduleCanvas.periodRU(days))")
                reply(say("Scheduled purchases: \(asset.symbol) for \(Fmt.usd(usdc)) \(every) — ≈ \(Fmt.usd(monthly)) a month. The first one is on the canvas: its Confirm buys now and turns the schedule on, Cancel leaves none. The next ones start \(Fmt.date(schedule.next)) and run while ihatecrypto is open. Each goes through the same checks and signing.",
                          "Регулярные покупки: \(asset.symbol) на \(Fmt.usd(usdc)) \(every) — ≈ \(Fmt.usd(monthly)) в месяц. Первая — карточкой на холсте: Confirm купит сейчас и включит расписание, Cancel не оставит его. Следующие пойдут с \(Fmt.date(schedule.next)), пока ihatecrypto открыт. Каждая проходит те же проверки и подпись."))
                await handleWallet(.buy(asset, usdc: usdc), quiet: true)
                if case .wallet(.buy(let a, _))? = pendingAction, a.symbol == asset.symbol { firstBuyOf = schedule }
                return
            case .stopSchedules:
                let n = schedules.count
                schedules = []
                // ihatecrypto's own schedules only. A Jupiter recurring order keeps buying on chain, and stopping it is a
                // move with a card of its own: the answer names it, never «there were none» over one (the 2026-11-18 audit).
                // Its own answer first: Jupiter's list can hang for minutes, and the stop is done already.
                reply(Self.schedulesStopped(n, in: replyLanguage))
                let running = try? await e.jupiterDCAOrders()
                if let running { jupiterDCAs = running.isEmpty ? nil : running }
                if let still = Self.jupiterStillBuys(running?.count, in: replyLanguage) { reply(still) }
                return
            case .buy(let asset, let usdc): _ = try await e.swap(asset, buy: true, amount: usdc, equity: equity, shown: jupiterShown.flatMap { $0.command == command ? $0.out : nil })
            case .jupiterDCA(let asset, let usdc, let orders, let every):
                _ = try await e.jupiterDCA(asset, usdc: usdc ?? 0, orders: orders ?? WalletCommand.jupiterDCAOrders(for: usdc ?? 0), every: every)
                jupiterDCAs = try? await e.jupiterDCAOrders()
            case .jupiterDCACancel(let asset):
                _ = try await e.cancelJupiterDCA(asset)
                jupiterDCAs = (try? await e.jupiterDCAOrders()).flatMap { $0.isEmpty ? nil : $0 }
            case .jupiterDCAOrders:
                let orders = try await e.jupiterDCAOrders()
                jupiterDCAs = orders.isEmpty ? nil : orders
                reply(orders.isEmpty ? say("No Jupiter DCA is running.", "Jupiter DCA сейчас не запущен.")
                      : say("Running Jupiter DCA: \(orders.count). They're on the canvas.", "Запущено Jupiter DCA: \(orders.count). Они на холсте."))
                return
            case .sell(let asset, let amount): _ = try await e.swap(asset, buy: false, amount: amount, shown: jupiterShown.flatMap { $0.command == command ? $0.out : nil })
            }
            finish(true)
        } catch {
            // Sent, but no outcome came back: it may well have gone through, and a second try would pay twice.
            let sent = ownsBoard ? unsettled(since: started) : []
            // Gone through, then a step after it failed: it stays done, so it's said with its links and never offered again.
            let went = ownsBoard && sent.isEmpty ? wentThrough(since: started, then: error) : nil
            if let went {
                reply(went)
            } else if sent.isEmpty, let costly = error as? CostlyMove {
                // More lost than a move may lose on its own: asked, not refused (the user: «показывать диалог и спрашивать
                // Send anyway?»). The cards run it again with that loss accepted, or leave it.
                costlyMove = (command, costly)
                reply(costly.localizedDescription + say(" Send it anyway?", " Отправить всё равно?"))
                // Kamino's first-deposit rent: Jupiter Lend takes the same deposit without it, one card away.
                let lend: WalletCommand? = if case .kamino(deposit: true, symbol: let s, amount: let a?) = command, ["USDC", "SOL"].contains(s) { .lendDeposit(s, a) } else { nil }
                // A swap past the price-impact cap: the part that moves the price about 1% now, the rest later — the same command
                // run for less (Self.sendPart), never its words parsed again (a token by its mint would come back as its namesake).
                let part: [ChatRouter.Option] = costly.part.flatMap { p in
                    command.with(amount: p.amount) == command ? nil
                        : [ChatRouter.Option(title: say("\(Fmt.num(p.amount, maxFraction: 6)) \(p.symbol) now · price moves ≈ 1%",
                                                        "\(Fmt.num(p.amount, maxFraction: 6)) \(p.symbol) сейчас · цена сдвинется ≈ на 1%"),
                                             comment: say("The rest later, in parts: each one loses less", "Остальное позже, частями: каждая теряет меньше"),
                                             command: Self.sendPart, recommended: true)]
                } ?? []
                // Unpriced, the loss is said by the impact itself.
                let loss = costly.lost > 0 ? (say("≈ \(Fmt.usd(costly.lost)) lost", "потеря ≈ \(Fmt.usd(costly.lost))"))
                    : say("price moves \(Fmt.num((costly.impact ?? 0) * 100, maxFraction: 1))%", "цена сдвинется на \(Fmt.num((costly.impact ?? 0) * 100, maxFraction: 1))%")
                offerCards(part + [
                        ChatRouter.Option(title: say("Send anyway · \(loss)", "Отправить всё равно · \(loss)"),
                                          comment: costly.localizedDescription, command: Self.sendAnyway),
                    ] + (lend.map { [ChatRouter.Option(title: say("Jupiter Lend instead · no rent", "Лучше в Jupiter Lend · без аренды"),
                                                       comment: say("The same deposit, no accounts to pay for", "Тот же депозит, без платы за аккаунты"), command: $0.summary)] } ?? []) + [
                        ChatRouter.Option(title: say("Cancel", "Отмена"), comment: say("Nothing was signed", "Ничего не подписано"), command: Self.leaveCostly),
                ])
            } else if sent.isEmpty {
                reply(say("Failed: ", "Не вышло: ") + error.localizedDescription)
                if ownsBoard { noteFailure(confirmedRoute?.title ?? readable(Self.canvasTitle(command)), error) }
            } else {
                reply(say("Sent, status unknown: ", "Отправлено, статус неизвестен: ") + error.localizedDescription + " "
                      + say("Check before doing it again: ", "Проверь, прежде чем повторять: ") + sent.joined(separator: " · "))
            }
            finish(false, unknown: !sent.isEmpty || went != nil)
        }
        await refresh()
    }

    /// This wallet's open limit orders for the board, 1Click's (with its key) and Jupiter's: empty for none, nil when
    /// neither answered. The NEAR account, which only the signer names, counts as one of its addresses.
    func ownLimitOrders(_ e: Executor) async -> [Executor.LimitOrderView]? {
        if OneClick.key != nil, nearAddress == nil { nearAddress = try? await SignerClient().send(.nearAddress).nearAddress }
        let near = nearAddress
        async let jupiter = try? e.jupiterLimitOrders()
        let oneClick = OneClick.key == nil ? [] : (try? await e.limitOrders(near: near))?.map(\.view)
        let j = await jupiter
        // Without the key 1Click isn't asked: then Jupiter's read alone says whether there's an answer.
        if j == nil, OneClick.key == nil || oneClick == nil { return nil }
        return (oneClick ?? []) + (j ?? [])
    }

    /// Cancels open orders on both venues: Jupiter's are closed by transactions of the wallet's own (money only comes
    /// back), 1Click's by its key. `coin`: as `limitCancel` holds it (nil, a coin, «id:<id>»; Jupiter's ids are «jup:…»).
    func cancelLimits(_ coin: String?, _ e: Executor) async throws -> String {
        let id = coin.flatMap { $0.hasPrefix("id:") ? String($0.dropFirst(3)) : nil }
        var said: [String] = [], gone = false
        if id.map({ !$0.hasPrefix("jup:") }) ?? true, OneClick.key != nil {
            if nearAddress == nil { nearAddress = try? await SignerClient().send(.nearAddress).nearAddress }
            do {
                let line = try await e.cancelLimitOrders(coin, near: nearAddress)
                if !line.hasPrefix("No open") && !line.hasPrefix("That limit order") { said.append(line); gone = true }
            } catch { said.append(error.localizedDescription) }
        }
        if let id, !id.hasPrefix("jup:"), OneClick.key == nil {
            said.append("That order is NEAR Intents': closing it needs the NEAR Intents key (Settings › General).")
        }
        if id.map({ $0.hasPrefix("jup:") }) ?? true {
            do {
                let j = try await e.cancelJupiterLimits(id: id.map { String($0.dropFirst(4)) }, coin: id == nil ? coin : nil)
                if !j.done.isEmpty {
                    gone = true
                    said.append("Closed on Jupiter: \(j.done.joined(separator: ", ")). What they held is back in the wallet with their rent.")
                }
                if !j.failed.isEmpty { said.append("Not closed: \(j.failed.joined(separator: ". ")).") }
            } catch { said.append("Jupiter's orders weren't read: \(error.localizedDescription)") }
        }
        guard gone || !said.isEmpty else {
            return id != nil ? "That limit order isn't open any more." : coin.map { "No open limit order on \($0)." } ?? "No open limit orders."
        }
        if !gone { throw ExecutionError(said.joined(separator: " ")) }
        return said.joined(separator: " ")
    }

    /// The two cards after a move the loss cap stopped: what they carry instead of a chat command.
    static let sendAnyway = "send anyway", leaveCostly = "leave it as is", sendPart = "send the part that moves the price about 1%"

    /// The wallet's tokens of a Backpack stock on Solana, by its mint, or its SOL; nil before the balance loads.
    func heldOnSolana(_ stock: String) -> Decimal? {
        if stock == "SOL" { return solana?.sol }
        guard let s = solana, let mint = WalletCommand.kaminoStockMints[stock] else { return nil }
        return s.tokens.first { $0.contract == mint }?.amount ?? 0
    }

    /// «Buy the token 0x… for 2 USDC on Robinhood Chain»: the summary as a canvas title.
    static func canvasTitle(_ command: WalletCommand) -> String { command.summary.prefix(1).uppercased() + command.summary.dropFirst() }

    /// The card shows the position instead of a plan: just executed, or a position in this asset is already open
    /// (after a restart too). One plan per asset: the rest is done with position commands.
    var managesPosition: Bool { executed == intent || positions.contains { $0.coin == intent.asset } }

    /// The market picker: sets the plan's instrument as if the user had typed it.
    func choose(_ market: Market) async {
        guard market.name != intent.asset else { return }
        let before = intent
        intent.asset = market.name
        reply("Market: \(IntentParser.pretty(market.name)) · Hyperliquid\(market.dex.map { " \($0)" } ?? "") — \(market.group.rawValue.lowercased()). " + (intent.changes(from: before).isEmpty ? "" : "Plan recalculated.") + outcomeLine)
        await refreshQuote()
        startPlanReview()
    }

    /// Markets of one group, most traded first.
    func markets(_ group: Market.Group, limit: Int) -> [Market] {
        Array(markets.values.filter { $0.group == group }.sorted { $0.volume24h > $1.volume24h }.prefix(limit))
    }

    /// Whether this Hyperliquid account approved ihatecrypto's fee, for Settings; nil when Hyperliquid didn't answer.
    func loadFeeApproval() async {
        let user = hlAddress
        let approved = user.isEmpty ? nil : await Executor.allowedFee(user).map { $0 >= HLBuilder.fee }
        if user == hlAddress { feeApproved = approved }
    }

    /// Card commands of the second check's notice below.
    static let jevOpenRouterOn = "let the second check use openrouter", jevOpenRouterOff = "keep the second check on the chat's model"

    /// Card commands of the offer below.
    static let tradingKeyOn = "approve the hyperliquid trading key", tradingKeyLater = "leave the hyperliquid trading key off"

    /// The app-long loop: refresh, exit rules, regular purchases. Faster while exit rules exist, so a trailing
    /// stop does not lag a minute behind the price.
    func watch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(exitRules.isEmpty && alerts.isEmpty && loanGuards.isEmpty ? 30 : 10))
            await refresh()
            checkAlerts()
            await checkLoanGuards()
            await guardPositions()
            if limitFollow == nil {
                limitFollow = Task { [weak self] in
                    await self?.followLimitOrders()
                    self?.limitFollow = nil
                }
            }
            // A scheduled buy can wait on Touch ID with no one at the Mac: it runs beside the loop, so refreshes and alerts
            // go on meanwhile (the 2026-10-22 review). While it signs, `executing` keeps other moves from starting.
            if scheduledRun == nil {
                scheduledRun = Task { [weak self] in
                    await self?.runSchedules()
                    await self?.runDueTask()
                    self?.scheduledRun = nil
                }
            }
            remindTopUp()
        }
    }

    /// After a buy's run: its next date, or the one it had when «Run now» made this run an extra one.
    func advanceSchedule(_ i: Int) {
        schedules[i].advance()
        if let kept = TaskRun.kept.removeValue(forKey: "buy:\(schedules[i].symbol)") { schedules[i].next = kept }
    }

}

/// What the wallet will sign and what happens to each balance, before anything is signed.
struct ConfirmSheet: View {
    @Environment(Workspace.self) private var ws
    @State private var acknowledged = false
    /// The steps, the balances and the checks under «How ›».
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.ui(22, .heavy))
                    if ws.prepared != nil, ws.signerWallet != nil {
                        Text("Look it over, then sign with \(Presence.name).").font(.ui(13)).foregroundStyle(.secondary)
                    }
                    if let p = ws.prepared {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text("numbers refreshed \(Int(context.date.timeIntervalSince(p.preparedAt))) s ago · after 45 s they are recalculated")
                                .font(.ui(10)).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                if ws.prepared != nil, ws.preparing {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(refreshing ? "refreshing numbers" : "checking signatures") }
                        .font(.ui(10, .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(.fill.tertiary))
                } else if ws.prepared != nil {
                    let warned = concern || ws.prepared?.overLimit.isEmpty == false
                    Text(warned ? "check the warning" : "all checks passed").font(.ui(10, .semibold))
                        .foregroundStyle(warned ? Color.orange : Brand.profit)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill((warned ? Color.orange : Brand.profit).opacity(0.12)))
                }
            }
            if let p = ws.prepared {
                // Variant W2 «You give, they get» (owner, 2026-11-05): the margin that goes in and the position it buys,
                // as coins; the risk in plain lines; the checks in one line, their details a click away.
                giveGet(p)
                VStack(alignment: .leading, spacing: 9) {
                    line("shield.lefthalf.filled", "If the stop hits", "−\(Fmt.usd(p.sizing.lossAtStopUSD))", Brand.loss)
                    if let take = p.sizing.profitAtTakeUSD { line("arrow.up.forward", "If the take hits", "+\(Fmt.usd(take))", Brand.profit) }
                    line("dollarsign", "Fees, in and out at the stop", "\(Fmt.usd(p.sizing.feesUSD)) · ours \(Fmt.usd(p.sizing.builderFeesUSD))", nil)
                    if let b = p.bridge { line("arrow.left.arrow.right", "First from Solana", "\(Fmt.num(b.spend)) USDC · fees \(b.feesUSD)", nil) }
                }
                Button { withAnimation(.snappy) { details.toggle() } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: concern ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 17)).foregroundStyle(concern ? Color.orange : Brand.profit)
                        Text(concern ? "The second check has a doubt: read it before you sign" : "We checked it matches what you asked")
                        Spacer(minLength: 6)
                        Text(details ? "Hide" : "How ›").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                    .background(RoundedRectangle(cornerRadius: 14).fill((concern ? Color.orange : Brand.profit).opacity(0.08)))
                }
                .buttonStyle(.plain).pointerStyle(.link)
                if details || concern {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("WHAT WILL BE SIGNED · \(p.steps.count) \(p.steps.count == 1 ? "ACTION" : "ACTIONS")")
                            .font(.ui(11, .semibold)).tracking(0.8).foregroundStyle(.secondary)
                        ForEach(Array(p.steps.enumerated()), id: \.offset) { n, step in
                            HStack(spacing: 12) {
                                icon(for: step, asset: p.market.name)
                                Text(step).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Text("\(n + 1)").font(.ui(10, .bold)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 14).fill(.fill.quaternary))
                        }
                    }
                    HStack(alignment: .top, spacing: 12) {
                        box("WHAT CHANGES") { ForEach(p.changes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) } }
                        box("CHECKS") {
                            Label("Recipients are yours only, programs are on the list, the simulation matches the plan.", systemImage: "checkmark.shield")
                            ForEach([ws.planReview, ws.txReview].compactMap { $0 }, id: \.text) { r in
                                Label(r.text, systemImage: r.concern ? "exclamationmark.triangle.fill" : "checkmark.seal")
                                    .foregroundStyle(r.concern ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                            }
                            if let note = ws.jevNote { Label(note, systemImage: "info.circle").foregroundStyle(.secondary) }
                            if ws.preparing {
                                HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(refreshing ? "Numbers older than 45 s: recalculating them…" : "The second check is reading the signatures…") }
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                // Variant D (owner, 2026-11-12): over a risk limit the sheet says it in amber; with «Ask me» Sign waits for a tick.
                if !p.overLimit.isEmpty {
                    Label(p.overLimit.joined(separator: " "), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Brand.jevInk).fixedSize(horizontal: false, vertical: true)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.12)))
                    if p.mustAccept {
                        Toggle("I accept losing \(Fmt.usd(p.sizing.lossAtStopUSD)) at the stop on this trade",
                               isOn: Binding(get: { ws.prepared?.accepted ?? false }, set: { ws.prepared?.accepted = $0 }))
                            .disabled(ws.preparing)
                    }
                }
                if concern {
                    Toggle("I understand the second check's warning and execute anyway", isOn: $acknowledged)
                        // Ticked while Jev still reads, it would pass a signature warning nobody has seen yet.
                        .disabled(ws.preparing)
                }
            } else if ws.preparing {
                HStack { ProgressView().controlSize(.small); Text("Plan check, quote, transaction and simulation…").foregroundStyle(.secondary) }
            }
            if let error = ws.executionError {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(Brand.loss)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Brand.blockedTint))
                if failed {
                    Text("The plan may be out of date. Try again recalculates it from now — prices, balances and a new bridge quote — and prepares it again. Nothing is signed.")
                        .font(.ui(10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Text(ws.signerWallet == nil
                     ? "Signing is available in the app once the key is in secure storage. This is a preview only."
                     : ws.preparing && ws.prepared != nil
                     ? (refreshing ? "Sign opens once the new numbers are checked." : "Sign opens once the second check has read the signatures.")
                     : "A separate process signs. The model and websites never see the key.")
                    .font(.ui(10)).foregroundStyle(.secondary)
                Spacer()
                Button(ws.signerWallet == nil ? "Close" : "Cancel") { ws.cancelPreparation() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                if failed {
                    Button { Task { await ws.rerunPlan() } } label: {
                        Label("Try again", systemImage: "arrow.clockwise").font(.ui(14, .bold)).padding(.horizontal, 6)
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accent)
                    .controlSize(.large)
                } else if ws.signerWallet != nil {
                    Button { Task { await ws.confirmExecution() } } label: {
                        Label(ws.ledgerActive ? "Sign · Ledger" : "Sign · \(Presence.signShort)", systemImage: ws.ledgerActive ? "hand.point.up.left.fill" : Presence.signIcon).font(.ui(14, .bold))
                            .padding(.horizontal, 6)
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(Brand.accent)
                    .controlSize(.large)
                    .disabled(ws.prepared == nil || ws.preparing || (concern && !acknowledged) || ws.executing
                               || (ws.prepared.map { $0.mustAccept && !$0.accepted } ?? false))
                }
            }
        }
        .font(.ui(13))
        .padding(26)
        .frame(width: 600)
        // A failed preparation is a short note, not a tall empty sheet.
        .frame(minHeight: ws.prepared == nil ? 0 : 460)
        // A stale plan is prepared again under the open sheet: a tick given to the old warning mustn't pass a new one.
        .onChange(of: ws.prepared?.preparedAt) { acknowledged = false }
    }

    /// The preparation stopped with an error and there is nothing to sign: offer to run the plan again.
    private var failed: Bool { ws.prepared == nil && ws.executionError != nil && !ws.preparing }

    private var title: String {
        guard let p = ws.prepared else { return ws.executionError == nil ? "Preparing the trade" : "Couldn’t prepare the trade" }
        return "Sign: \(p.intent.side == .long ? "long" : "short") \(IntentParser.pretty(p.market.name))"
    }

    /// What each step touches, before the words: the bridge, the exchange, the asset, the protection.
    @ViewBuilder private func icon(for step: String, asset: String) -> some View {
        if step.hasPrefix("Relay") { TokenLogo(name: "relay", size: 28) }
        else if step.hasPrefix("NEAR") || step.contains("1Click") { TokenLogo(name: "usdc", size: 28) }
        else if step.hasPrefix("Leverage") || step.hasPrefix("Transfer") { TokenLogo(name: "hype", size: 28) }
        else if step.hasPrefix("Long") || step.hasPrefix("Short") { AssetBadge(coin: asset, size: 28, dark: true) }
        else if step.hasPrefix("Stop") { Image(systemName: "shield.lefthalf.filled").font(.system(size: 16)).frame(width: 28, height: 28).foregroundStyle(Brand.profit) }
        else if step.hasPrefix("Trailing") { Image(systemName: "arrow.up.forward").frame(width: 28, height: 28).foregroundStyle(Brand.jevCursor) }
        else { Image(systemName: "checkmark.circle").frame(width: 28, height: 28).foregroundStyle(.secondary) }
    }

    /// You give the margin, from where it is; you get the position. Coins with their network, the mascot between.
    private func giveGet(_ p: Executor.Prepared) -> some View {
        let from: (logo: String, name: String) = p.bridge != nil || p.openVia1Click != nil ? ("sol", "Solana")
            : p.fundFrom.map { ($0.net.key, $0.net.name) } ?? ("hype", "Hyperliquid")
        let long = p.intent.side == .long
        func coin(_ face: some View, badge: some View) -> some View {
            face.frame(width: 58, height: 58).overlay(alignment: .bottomTrailing) { badge.offset(x: 5, y: 5) }
        }
        return HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 7) {
                Text("YOU GIVE").font(.ui(11, .semibold)).tracking(0.8).foregroundStyle(.secondary)
                coin(TokenLogo(name: "usdc", size: 58), badge: TokenLogo(name: from.logo, size: 24, round: true))
                Text(Fmt.usd(p.sizing.margin)).font(.ui(26, .bold)).monospacedDigit()
                Text("USDC margin from \(from.name)").font(.ui(12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 20).fill(.fill.quaternary))
            VStack(spacing: 6) {
                BrandLogo(size: 46, mood: .waiting)
                Image(systemName: "arrow.right").font(.system(size: 16, weight: .semibold)).foregroundStyle(Brand.accentInk)
                Text("×\(p.leverage)").font(.ui(11, .semibold)).foregroundStyle(Brand.accentInk)
            }
            .frame(width: 58)
            VStack(spacing: 7) {
                Text("YOU GET").font(.ui(11, .semibold)).tracking(0.8).foregroundStyle(Brand.accentInk)
                coin(AssetBadge(coin: p.market.name, size: 58, dark: true),
                     badge: Text(long ? "LONG" : "SHORT").font(.ui(9, .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2).background(Capsule().fill(long ? Brand.profit : Brand.loss)))
                Text(Fmt.usd(p.sizing.notional)).font(.ui(26, .bold)).monospacedDigit()
                Text("\(long ? "a long" : "a short") on \(IntentParser.pretty(p.market.name).components(separatedBy: " (").first ?? p.market.name) · \(Fmt.num(p.sizing.size, maxFraction: 6))")
                    .font(.ui(12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16).padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 20).fill(Brand.accent.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Brand.accent.opacity(0.35)))
        }
    }

    /// One plain line: an icon, what it is, and its number.
    private func line(_ icon: String, _ what: String, _ value: String, _ tint: Color?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).frame(width: 22).foregroundStyle(tint ?? .secondary)
            Text(what)
            Spacer(minLength: 6)
            Text(value).font(.ui(13, .semibold)).monospacedDigit().foregroundStyle(tint ?? .primary)
        }
    }

    private func box(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.ui(11, .semibold)).tracking(0.8).foregroundStyle(.secondary)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.cardBorder))
    }

    private var concern: Bool { ws.planReview?.concern == true || ws.txReview?.concern == true }
    /// A stale confirmation is prepared again under the old steps: the wait is new numbers first, the second check after.
    private var refreshing: Bool { ws.preparing && ws.prepared?.isFresh == false }

}

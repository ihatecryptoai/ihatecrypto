import DeFiYields
import EVMChain
import ExecutionCore
import Foundation
import GuardJev
import HyperliquidSigning
import IhatecryptoCore
import JupiterSwap
import SignerAPI
import SwiftUI
import TradeExecution
@preconcurrency import UserNotifications
import WalletCore

// The rest of running a plan: what's checked before a card, the schedules, the signer's switches (Execution.swift runs it).
extension Workspace {
    /// What went out since `start` with no outcome yet — signed in the journal and nothing after: a receipt that didn't
    /// come, a Relay order still on its way. Each as where to look.
    func unsettled(since start: Date) -> [String] { signed(since: start) { try $0.unresolved() } }

    /// «Went through: <links>. Then: <error>. Don't repeat it — check first.» when something this move signed since `start`
    /// went through before it failed (Journal.wentThrough): a balance read the node throttled right after a swap, a
    /// bridge's second leg. «Failed» with «Try again» there swapped, borrowed or bridged a second time. nil: nothing did.
    func wentThrough(since start: Date, then error: any Error) -> String? {
        let went = signed(since: start) { try $0.wentThrough() }
        guard !went.isEmpty else { return nil }
        let e = error.localizedDescription
        return say("Went through: ", "Прошло: ", "Se hizo: ") + went.joined(separator: " · ") + say(". Then: ", ". Потом: ", ". Después: ") + e
            + (e.hasSuffix(".") ? "" : ".") + say(" Don't repeat it — check first.", " Не повторяй, сначала проверь.", " No lo repitas: compruébalo antes.")
    }

    /// The journal's entries signed since `start`, each as where to look.
    private func signed(since start: Date, _ pick: (Journal) throws -> [Journal.Entry]) -> [String] {
        let from = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))   // the journal keeps whole seconds
        // A scheduled task's moves are the automation wallet's (executor).
        let solana = TaskRun.automation?.solana ?? solanaAddress
        return ((try? pick(Journal(url: journalURL))) ?? []).filter { $0.at >= from }.map { Self.whereToLook($0, solana: solana) }
    }

    /// What a scheduled buy says when it was sent and no outcome came back (`sent`: where to look, Workspace.unsettled);
    /// nil when nothing is out. Never «failed»: it may have bought, and buying the same by hand would pay twice.
    /// `next`: when the next one runs, nil when the schedule was stopped meanwhile.
    nonisolated static func scheduledBuyUnknown(_ symbol: String, error: String, sent: [String], next: String?, in language: String) -> String? {
        guard !sent.isEmpty else { return nil }
        let links = sent.joined(separator: " · "), e = error + (error.hasSuffix(".") ? "" : ".")
        let after = next.map { say("Next one: \($0).", "Следующая: \($0).", "La siguiente: \($0).", in: language) }
            ?? say("No next one: the schedule was stopped.", "Следующей не будет: расписание остановлено.", "No habrá siguiente: la programación se detuvo.", in: language)
        return say("Scheduled \(symbol) purchase was sent, status unknown: \(e) Check before buying it again: \(links). ",
                   "Регулярная покупка \(symbol) отправлена, статус неизвестен: \(e) Проверь, прежде чем покупать ещё раз: \(links). ",
                   "La compra programada de \(symbol) se envió y su estado es desconocido: \(e) Compruébalo antes de comprar otra vez: \(links). ", in: language) + after
    }

    /// What a position's move or an entry says when it stopped. `sent`: what it signed that has no outcome in the journal
    /// (Workspace.unsettled), each as where to look. With any, it is «Sent, status unknown» and the words to look before
    /// doing it again, never `failed` («Failed: »): an order whose reply was lost may have filled.
    nonisolated static func stopped(_ error: String, sent: [String], failed: String, in language: String) -> String {
        guard !sent.isEmpty else { return failed + error }
        let e = error + (error.hasSuffix(".") ? "" : "."), links = sent.joined(separator: " · ")
        return say("Sent, status unknown: \(e) Look at «portfolio» before doing it again: \(links).",
                   "Отправлено, статус неизвестен: \(e) Посмотри «портфель», прежде чем повторять: \(links).",
                   "Enviado, estado desconocido: \(e) Mira «portfolio» antes de repetirlo: \(links).", in: language)
    }

    /// What is said after it about Jupiter's recurring orders, which that stop doesn't touch: `count` still run on chain
    /// (nil: Jupiter didn't answer). They keep buying until their own cancel, which signs and has its own card. nil with
    /// none running. The words are each language's own, as its chat takes them.
    nonisolated static func jupiterStillBuys(_ count: Int?, in language: String) -> String? {
        switch count {
        case 0?: return nil
        case let j?:
            return say("Jupiter DCA still runs on chain (\(j)) and keeps buying: «cancel Jupiter DCA» stops it, on a card of its own.",
                       "Jupiter DCA по-прежнему работает в сети (\(j)) и продолжает покупать: его останавливает «отмени Jupiter DCA», отдельной карточкой.",
                       "Jupiter DCA sigue en marcha en la red (\(j)) y sigue comprando: «cancela Jupiter DCA» lo detiene, con su propia tarjeta.", in: language)
        case nil:
            return say("Jupiter didn't answer, so I couldn't check its recurring orders: «show Jupiter DCA» lists any that still buy.",
                       "Jupiter не ответил, поэтому его регулярные ордера я не проверил: «покажи Jupiter DCA» покажет те, что ещё покупают.",
                       "Jupiter no respondió, así que no pude comprobar sus órdenes periódicas: «muestra Jupiter DCA» enseña las que siguen comprando.", in: language)
        }
    }

    static func whereToLook(_ e: Journal.Entry, solana: String) -> String {
        switch e.chain {
        // A swap with no gas of ours, still «signed», is journaled by our signature, the second: an explorer finds it only by
        // the first, the sponsor's, so the wallet's page. Once through, its entry carries the sponsor's (Journal.wentThrough).
        case "solana": e.kind == .signed && e.note.contains("; Jupiter order ") ? Explorer.solanaAccount(solana) : Explorer.solanaTx(e.id)
        case "near": Explorer.nearTx(e.id)
        case "relay": "Relay order \(e.id)"
        case "1click": "1Click deposit \(e.id)"
        case "1click-order": "1Click limit order \(e.id) (say «show limit orders»)"
        case "x402": "x402 payment to \(e.note), signed and maybe still settling (authorization \(e.id.prefix(10))…)"
        case "layerzero": Explorer.layerZero(e.id)
        case "cctp": TransitDetails.links(e).first?.url.absoluteString ?? "CCTP \(e.id)"
        case "hyperliquid": "Hyperliquid «\(e.note)»"
        default: EVMNetwork.named(e.chain).map { "\($0.explorer)/tx/\(e.id)" } ?? "\(e.chain) \(e.id)"
        }
    }

    /// Jev reads each sized plan against the user's words; without OpenRouter the chat's model does. It can only warn.
    func reviewPlan() async {
        // Any sized plan, a stopped one too: a misread request («5 USDC» read as risk $5) is what the rules stop.
        guard let sizing = evaluation.sizing, intent != reviewedIntent || planReview == nil else { return }
        // Code first, second check on or off: the plan never holds more money or more risk than its command named.
        if let market, let why = Plan.moneyProblem(named: intent, sizing: sizing, market: market) {
            reviewedIntent = intent
            planReview = JevReview(label: "mismatch", confidence: 1, concern: true, text: why)
            jevNote = nil
            return
        }
        guard jevScreening else { planReview = nil; jevNote = nil; return }
        reviewedIntent = intent
        let requests = messages.filter(\.fromUser).map(\.text), lines = planLines, key = jevKey, client = llmClient(),
            language = replyLanguage, model = model
        // Both readers at once: the chat's model says what differs, the OpenRouter classifier adds a confident concern.
        @Sendable func byModel() async -> Result<String?, Error>? {
            guard let client else { return nil }
            do { return .success(try await ChatRouter.verifyPlan(requests: requests, plan: lines, language: language, client: client, model: model)) }
            catch { return .failure(error) }
        }
        @Sendable func byClassifier() async -> JevReview? {
            guard let key else { return nil }
            return try? await JevReviewer.plan(requests: requests, plan: lines, apiKey: key)
        }
        async let modelSays = byModel()
        async let classifierSays = byClassifier()
        let (m, c) = await (modelSays, classifierSays)
        if let c { FileHandle.standardError.write(Data("ihatecrypto plan check: \(c.label) \(c.confidence) «\(lines.first ?? "")»\n".utf8)) }
        guard intent == reviewedIntent else { return }   // the plan changed meanwhile: its own review follows
        // The model's reading decides; the classifier's reasonless alarm on right plans («лонг нефти на 5$») counts only
        // when the model couldn't answer.
        if case .success(let why)? = m {
            planReview = JevReview(label: why == nil ? "matches" : "mismatch", confidence: 1, concern: why != nil, text: why ?? "Matches your request.")
        } else if let c, c.concern {
            planReview = c
        } else if c != nil || { if case .success? = m { return true } else { return false } }() {
            planReview = JevReview(label: "matches", confidence: 1, concern: false, text: "Matches your request.")
        } else {
            planReview = nil
            jevNote = "The second check couldn't run" + (m.flatMap { if case .failure(let e) = $0 { ": \(e.localizedDescription)" } else { nil } } ?? ": connect a model in Settings › Sign-ins")
                + ". Only code checks apply."
            return
        }
        jevNote = nil
    }

    /// Fresh quote, the bridge transaction and its simulation, and Jev's reading of all of it. Nothing is signed.
    /// `rerun` (rerunPlan, Try again) first recalculates the plan from now: balances, prices and a new bridge quote.
    func prepareExecution(rerun: Bool = false) async {
        // No wallet to prepare for (its addresses went since): nothing to show, the sheet closes.
        guard let wallet = previewWallet else { cancelPreparation(); return }
        // Sign stays locked from the press to Jev's answer, the plan's own check included. Only the newest preparation
        // writes: a later press or Cancel takes over, so an older one ending never unlocks Sign on signatures still read.
        preparation += 1
        let run = preparation
        preparing = true
        executionError = nil
        txReview = nil
        defer { if run == preparation { preparing = false } }
        // The sheet stays up («Preparing the trade») through the refresh instead of closing and coming back.
        if rerun { prepared = nil; await refresh() }
        // The plan's second check may still be reading it: its warning must be on the card before anything is prepared.
        await planReviewTask?.value
        guard run == preparation else { return }
        // A stale confirmation redone under the sheet goes too: its old steps can't be signed.
        if let stop = missingTradingKey ?? tradeRefusal ?? twapRefusal { prepared = nil; executionError = stop; return }
        if openVia1Click == nil, let q = quote, q.opening, fundingNet == nil, q.alternativeFee != nil { prepared = nil; askOpeningRoute(q); return }
        do {
            let p = try await executor(wallet).prepare(intent, policy: policy, openVia1Click: openVia1Click == true, spot: spotHoldings ?? [:],
                                                       capitalElsewhere: capitalElsewhere)
            guard run == preparation else { return }
            prepared = p
            if jevScreening, let key = jevKey {
                let review = try? await JevReviewer.transactions(plan: planLines, signatures: p.steps, changes: p.changes, apiKey: key)
                guard run == preparation else { return }
                txReview = review
            }
        } catch {
            guard run == preparation else { return }
            prepared = nil
            executionError = error.localizedDescription
            noteFailure("Prepare the \(intent.side == .long ? "long" : "short") \(IntentParser.pretty(intent.asset))", error)
            await explainFailure()
        }
    }

    /// Cancel in the confirmation sheet: the preparation under way stops writing, and the sheet closes at once.
    func cancelPreparation() {
        preparation += 1
        preparing = false
        prepared = nil
        executionError = nil
    }

    func confirmExecution() async {
        // Prepared isn't ready to sign while the second check still reads the signatures (or a stale plan is redone).
        guard !preparing, let p = prepared, let wallet = signerWallet else { return }
        guard p.isFresh else {
            // The bridge transaction's blockhash is about to expire: show fresh numbers and ask again.
            await prepareExecution()
            // Only over new numbers: a Cancel meanwhile closed the sheet, and a failed refresh keeps its own reason.
            if prepared != nil, executionError == nil { executionError = "Numbers refreshed: the confirmation was older than 45 seconds." }
            return
        }
        // The signature gets its own activity, with the plan exactly as it was signed.
        let signedPlan = canvasBubbles()
        beginActivity(.execution, title: "Signed: \(p.intent.side == .long ? "long" : "short") \(IntentParser.pretty(p.market.name))", coin: p.market.name)
        updateActivity { $0.bubbles = signedPlan?.bubbles ?? []; $0.lines = p.steps }
        prepared = nil
        executing = true
        defer { executing = false }
        var done = false
        let started = Date()
        do {
            let opened = try await executor(wallet).execute(p)
            done = true
            // Always replaced: rules left from an earlier position in the same coin must not steer this one.
            let partial = opened.partialTake != nil || (opened.pending && p.intent.partialTake == true)
            // A trailing stop the exchange holds needs nothing from the app; one that didn't go on (or a limit's) is moved here.
            let trailing = opened.trailingOnExchange ? nil : p.intent.trailingPct
            if partial || trailing != nil || opened.twapId != nil {
                var rules = ExitRules(openedSize: opened.size, entry: opened.entry, long: p.intent.side == .long,
                                      breakevenAfterPartial: partial, trailingPct: trailing)
                rules.partialOrderPending = opened.pending && p.intent.partialTake == true
                rules.twapId = opened.twapId
                rules.twapRisk = opened.twapId.map { _ in p.sizing.lossAtStopUSD }
                exitRules[opened.asset] = rules
                keepAwakeForTwaps()
                partialTries[opened.asset] = nil
                stopTries[opened.asset] = nil
            } else {
                exitRules[opened.asset] = nil
            }
            let protection = "stop \(Fmt.price(opened.stop))\(opened.take.map { ", take-profit \(Fmt.price($0))" } ?? "")"
            if let id = opened.twapId, let minutes = p.intent.twapMinutes {
                reply("TWAP \(id) runs on Hyperliquid: \(Fmt.num(opened.size, maxFraction: 6)) \(opened.asset) over \(TradeIntent.duration(minutes)), the first part at \(Fmt.price(opened.entry)), \(protection) for the whole position. «cancel the TWAP» stops the rest.")
            } else {
                reply("Done: \(opened.asset) \(Fmt.num(opened.size, maxFraction: 6)) at \(Fmt.price(opened.entry)), \(protection).")
            }
        } catch {
            // The executor closes a position it opened when its stop doesn't go on: that close is ours too.
            closedByUs[p.market.name] = Date()
            // An entry, a stop or a bridge signed with no outcome yet may be there: never «stopped» with the model's cards
            // to try it again, which would open the position twice (as in move() and manage()).
            let sent = unsettled(since: started)
            if !sent.isEmpty {
                reply(Self.stopped(error.localizedDescription, sent: sent, failed: "", in: replyLanguage))
            } else if let went = wentThrough(since: started, then: error) { reply(went) } else {
                reply("Execution stopped: \(error.localizedDescription)")
                noteFailure("\(p.intent.side == .long ? "Long" : "Short") \(IntentParser.pretty(p.market.name))", error)
            }
        }
        await refresh()
        // Only now, with the new position loaded: flipped before, the plan left the canvas and the position's board
        // came only after this refresh, so the canvas stood empty in between.
        if done { executed = intent }
    }

    /// After execution «take closer» or «stop 2%» are about the open position: its orders move on the exchange
    /// instead of a new plan starting. Only stop and take may change; anything else is a new plan.
    /// `confirm`: a model read the message, so the new orders wait on a card for Confirm, like any other model reading
    /// that touches a position. Every chat message goes through the model, so a typed «stop 2%» waits too; only the
    /// no-model path (`confirm: false`) moves them at once.
    /// «stop at $X» past the per-trade limit, in «Ask me» or «Just warn»: the sentence its card or reply says. nil when it's
    /// within the limit, when it isn't a stop move, or in «Block» (the executor refuses it there).
    func stopOverLimit(_ command: PositionCommand, coin: String) -> String? {
        guard policy.limitMode != .block, case .stopTo(let stop) = command,
              let p = positions.first(where: { $0.coin == coin && $0.size != 0 }), let equity, equity > 0 else { return nil }
        let loss = max(0, p.size > 0 ? p.entry - stop : stop - p.entry) * abs(p.size) + abs(p.size) * (p.entry + stop) * RiskCalc.tradeFee
        guard loss / equity * 100 > policy.maxRiskPct else { return nil }
        return "A stop at \(Fmt.price(stop)) means −\(Fmt.usd(loss)), \(Fmt.pct((loss / equity * 100).rounded(1, .plain))) of capital. The rule: at most \(Fmt.pct(policy.maxRiskPct))."
    }

    /// The loop's look at limit orders. The wallet's orders are read once when its journal holds one not settled (at launch,
    /// after a wallet switch), so they're followed with no «show limit orders». Then, while the board shows them: an order
    /// that filled or expired leaves the board and is said in the chat and as a notification, with what came and its price
    /// after the fees. A canceled one isn't: the cancel said it. The journal is brought up to date for what left.
    func followLimitOrders() async {
        guard let w = previewWallet else { return }
        let e = executor(w)
        if limitOrderList == nil, limitFollowed != w.solana {
            guard await e.followsLimitOrders else { limitFollowed = w.solana; return }
            // Unread (1Click silent): asked again next tick. This read also brings the journal up to date.
            guard let list = await ownLimitOrders(e), previewWallet?.solana == w.solana else { return }
            limitFollowed = w.solana
            if limitOrderList == nil, !list.isEmpty { limitOrderList = list }
            return
        }
        // What left the board is written down once its payout is final (it comes seconds after the fill): only those,
        // for at most 20 ticks each, so a payout 1Click never finishes isn't asked about forever.
        if !limitPayouts.isEmpty {
            let settled = await e.syncLimitJournal(only: Set(limitPayouts.keys))
            for (id, ticks) in limitPayouts { limitPayouts[id] = settled.contains(id) || ticks <= 1 ? nil : ticks - 1 }
        }
        // 1Click's orders are followed here; Jupiter's stay on the board until it's read again (their fill is money arriving).
        guard let shown = limitOrderList, shown.contains(where: { $0.venue == "1Click" }),
              let now = try? await e.limitOrders(near: nearAddress, sync: false).map(\.view) else { return }
        var left: [(Executor.LimitOrderView, Executor.LimitOrderEnd)] = []
        for o in shown where o.venue == "1Click" && !now.contains(where: { $0.id == o.id }) {
            // Unread: the board stays as it was and the next tick asks again, so a fill is never missed.
            guard let end = await e.limitOrderEnd(o.id) else { return }
            left.append((o, end))
        }
        // Changed meanwhile (a cancel, a new order, another wallet): this read is the old one's.
        guard limitOrderList == shown, previewWallet?.solana == w.solana else { return }
        let kept = now + shown.filter { $0.venue != "1Click" }
        limitOrderList = kept.isEmpty ? nil : kept
        for (o, _) in left { limitPayouts[o.id] = 20 }
        for (o, end) in left where ["FILLED", "EXPIRED"].contains(end.status) {
            let lines = Self.limitEndWords(o, end)
            let body = say(lines.en, lines.ru)
            reply(body, note: "NEAR Intents · limit order")
            notify(.orders, end.status == "FILLED" ? say("Limit order filled: \(o.coin)", "Лимитка исполнилась: \(o.coin)")
                                                   : say("Limit order expired: \(o.coin)", "Лимитка истекла: \(o.coin)"),
                   body, record: false, schedule: "limit:\(o.coin)")
        }
    }

    /// The open orders said in the chat: each one, not only their count. nil for none.
    nonisolated static func limitListWords(_ list: [Executor.LimitOrderView]) -> (en: String, ru: String)? {
        guard !list.isEmpty else { return nil }
        let en = list.map { "\($0.sell ? "sell" : "buy") \(Fmt.num($0.coins, maxFraction: 6)) \($0.coin) at \(Fmt.usd($0.price))" }.joined(separator: " · ")
        let ru = list.map { "\($0.sell ? "продажа" : "покупка") \(Fmt.num($0.coins, maxFraction: 6)) \($0.coin) по \(Fmt.usd($0.price))" }.joined(separator: " · ")
        return list.count == 1 ? ("One open limit order: \(en). It's on the canvas.", "Один открытый лимитный ордер: \(ru). Он на холсте.")
            : ("\(list.count) open limit orders: \(en). They're on the canvas.", "Открытые лимитные ордера, \(list.count): \(ru). Они на холсте.")
    }

    /// A filled or expired limit order in words: what went in and what comes out, at what price with every fee in.
    nonisolated static func limitEndWords(_ o: Executor.LimitOrderView, _ end: Executor.LimitOrderEnd) -> (en: String, ru: String) {
        let coin = o.coin, cash = o.sell ? "USDC" : coin, limit = Fmt.usd(o.price)
        let order = "\(o.sell ? "sell" : "buy") \(Fmt.num(o.coins, maxFraction: 8)) \(coin) at \(limit)"
        let orderRU = "\(o.sell ? "продажа" : "покупка") \(Fmt.num(o.coins, maxFraction: 8)) \(coin) по \(limit)"
        var en = "", ru = ""
        if let price = end.price {
            let gave = Fmt.num(end.spent, maxFraction: 8), got = Fmt.num(end.got, maxFraction: o.sell ? 2 : 6)
            en = o.sell ? "sold \(gave) \(coin) for ≈ \(got) USDC" : "bought ≈ \(got) \(coin) for \(gave) USDC"
            ru = o.sell ? "продано \(gave) \(coin) за ≈ \(got) USDC" : "куплено ≈ \(got) \(coin) за \(gave) USDC"
            en += ", \(Fmt.usd(price)) a \(coin) with 1Click's fees and the network's (the order's price \(limit))"
            ru += ", \(Fmt.usd(price)) за \(coin) с комиссиями 1Click и сети (цена ордера \(limit))"
        }
        if end.status == "FILLED" {
            return en.isEmpty ? ("Limit order filled: \(order). The \(cash) comes to your own address.", "Лимитка исполнилась: \(orderRU). \(cash) придут на твой адрес.")
                : ("Limit order filled: \(en). The \(cash) comes to your own address.", "Лимитка исполнилась: \(ru). \(cash) придут на твой адрес.")
        }
        return ("Limit order expired: \(order)." + (en.isEmpty ? "" : " Before that it \(en).") + " What didn't fill comes back to the address it came from.",
                "Лимитка истекла: \(orderRU)." + (ru.isEmpty ? "" : " До этого \(ru).") + " Что не исполнилось, вернётся на адрес, откуда пришло.")
    }

    func movesMoney(_ command: WalletCommand, confirmed: Bool) -> Bool {
        switch command {
        case .yields, .sendTo, .receive, .schedule, .stopSchedules, .jupiterDCAOrders, .limitOrders: false
        case .allocate, .rebalance: confirmed
        default: true
        }
    }

    /// The USDC a move takes from a network read through Blockscout (Polygon, Ethereum, Tempo, HyperEVM, Optimism), read
    /// from its node now: Blockscout indexes a few seconds behind, and «move all USDC from Optimism to Solana» two seconds
    /// after 2 USDC landed there was refused with «Optimism has 0 USDC». Base, Arbitrum and Robinhood are read live anyway.
    func freshenSource(_ command: WalletCommand) async {
        // The USDT a move takes, the same way on each of USDT0's networks: 0.7 USDT that LayerZero had just landed on
        // Polygon read as «Polygon has 0 USDT» (2026-10-13).
        if case .usdt(let from, _, _, _) = command {
            guard let net = EVMNetwork.named(from), let token = USDT0.on(net.rpc.chainId)?.token, AddressCheck.isEVM(hlAddress),
                  let units = try? await net.rpc.tokenBalance(token, owner: hlAddress) else { return }
            let known = otherTokens.first { $0.chain == from && $0.contract == token }
            let fresh = Holdings.dollar(from, contract: token, amount: Decimal(units) / 1_000_000, symbol: known?.symbol ?? "USDT", icon: known?.icon)
            otherTokens = otherTokens.filter { !($0.chain == from && $0.contract == token) } + (units > 0 ? [fresh] : [])
            usdtRead = (from, fresh.amount, Date())
            return
        }
        let place: String? = switch command {
        case .evmToSolana(let n, _), .bridge(from: let n, to: _, _), .cctp(from: let n, to: _, _), .intents(from: let n, to: _, _): n
        case .buyOn(_, _, _, let from?): from
        default: nil
        }
        guard let place, !["base", "arbitrum", "robinhood", "solana"].contains(place), let net = EVMNetwork.named(place), AddressCheck.isEVM(hlAddress),
              let units = try? await net.usdcBalance(hlAddress) else { return }
        let fresh = Holdings.dollar(place, contract: net.usdc, amount: Decimal(units) / 1_000_000,
                                    icon: otherTokens.first { $0.chain == place && $0.contract == net.usdc }?.icon)
        otherTokens = otherTokens.filter { !($0.chain == place && $0.contract == net.usdc) } + (units > 0 ? [fresh] : [])
    }

    /// A loan against SOL with none up on Kamino yet: the words that put up SOL worth 2.5 times the loan and borrow in one
    /// go (a health factor of 2 at Kamino's 80% liquidation line for SOL, 2026-11-05), or the loan the wallet's SOL
    /// carries. 0.05 SOL stays out of it for the fees and the first deposit's rent (≈ 0.04); the move checks them exactly.
    func solLoanWay(_ usdc: Decimal, sol: Decimal) -> String? {
        guard let price = markets["SOL"]?.markPx, price > 0 else { return nil }
        let free = sol - Decimal(string: "0.05")!, need = (usdc * 5 / 2 / price).rounded(2, .up), x = Fmt.num(usdc)
        if need <= free {
            let n = Fmt.num(need, maxFraction: 2)
            return say("Nothing is up on Kamino yet. «borrow \(x) USDC on kamino against \(n) SOL» puts \(n) SOL up (≈ \(Fmt.usd(need * price)), 2.5 times the loan) and borrows in one go, nothing sold.",
                       "В Kamino пока ничего не заложено. «borrow \(x) USDC on kamino against \(n) SOL» заложит \(n) SOL (≈ \(Fmt.usd(need * price)), в 2,5 раза больше займа) и займёт за один раз, ничего не продавая.")
        }
        let have = Fmt.num(sol, maxFraction: 4)
        guard free >= Decimal(string: "0.01")! else {
            return say("Kamino lends USDC against SOL put up there, and the wallet has \(have) SOL: too little to put up and still pay the fees. Top up SOL first.",
                       "Kamino даёт USDC под заложенный SOL, а в кошельке \(have) SOL — слишком мало, чтобы заложить и заплатить комиссии. Сначала пополни SOL.")
        }
        let n = Fmt.num(free.rounded(2, .down), maxFraction: 2), can = Fmt.num((free * price * 2 / 5).rounded(2, .down))
        return say("The wallet's \(have) SOL carries about \(can) USDC at a health factor of 2: «borrow \(can) USDC on kamino against \(n) SOL» puts it up and borrows, a little SOL stays for the fees.",
                   "Твои \(have) SOL выдержат заём около \(can) USDC при факторе здоровья 2: «borrow \(can) USDC on kamino against \(n) SOL» заложит их и займёт, немного SOL останется на комиссии.")
    }

    /// A move that can't go through with what the wallet holds is said so at once, instead of a card whose Confirm
    /// could only fail («Sell 0 NEAR»).
    func refusalBeforeCard(_ command: WalletCommand, inChain: Bool = false) -> String? {
        if !inChain, let why = fundingShortfall(command) { return why }
        /// A move from a place that hasn't the money: said before the card, not after a failed signature. A balance not
        /// loaded yet leaves it to the move's own checks.
        func lacks(_ have: Decimal?, _ asked: Decimal?, _ place: String, _ unit: String = "USDC") -> String? {
            guard let have else { return nil }
            if have <= 0 {
                return say("\(place) has \(Fmt.num(have)) \(unit), so there’s nothing to move from there — nothing was prepared.",
                           "На \(place) \(Fmt.num(have)) \(unit) — оттуда нечего переводить, ничего не готовлю.")
            }
            if let asked, asked > have {
                return say("Only \(Fmt.num(have)) \(unit) is on \(place), less than \(Fmt.num(asked)). Say an amount up to that.",
                           "На \(place) только \(Fmt.num(have)) \(unit) — меньше, чем \(Fmt.num(asked)). Назови сумму не больше.")
            }
            return nil
        }
        switch command {
        case .withdrawToSolana(let asked): return lacks(hl?.withdrawable, asked, "Hyperliquid")
        case .kamino(deposit: false, symbol: "USDC", amount: let asked): return lacks(kaminoVault("USDC")?.tokens ?? kamino, asked, "Kamino")
        case .lendWithdraw("USDC", let asked): return lacks(lent("USDC"), asked, "Jupiter Lend")
        case .baseToSolana(let asked): return lacks(base?.usdc, asked, "Base")
        // «с базы на арбитрум» 50 with 1 there drew «Move 1 USDC» under «Понял: move 50»: the amount is said before the card.
        // Not inside a chain: a step before it may have just brought the money, and those balances load after the refresh.
        case .evmToSolana(let net, let asked) where !inChain, .bridge(from: let net, to: _, let asked) where !inChain:
            return lacks(usdc(on: net), asked, WalletCommand.placeName(net), net == "robinhood" ? "USDG" : "USDC")
        case .intents(let from, _, let asked) where !inChain:
            return lacks(from == "solana" ? solana?.usdc : usdc(on: from), asked, WalletCommand.placeName(from))
        // A private swap pays its USDC from the network named, its NEAR from the NEAR account: said before the card.
        case .swapPrivately(let a, let from, _, _, let asked) where !inChain && a.uppercased() == "USDC":
            return lacks(from == "solana" ? solana?.usdc : usdc(on: from), asked, WalletCommand.placeName(from))
        case .swapPrivately("NEAR", "near", _, _, let asked) where !inChain:
            return lacks(near, asked, "NEAR", "NEAR")
        // A limit order's deposit: a buy's USDC from its network, a sale's NEAR from the NEAR account, SOL from Solana.
        case .limitOrder(sell: false, coin: _, on: _, price: _, amount: let asked, usdcOn: let from, days: _) where !inChain:
            return lacks(from == "solana" ? solana?.usdc : usdc(on: from), asked, WalletCommand.placeName(from))
        case .limitOrder(sell: true, coin: "NEAR", on: "near", price: _, amount: let asked, usdcOn: _, days: _) where !inChain:
            return lacks(near, asked, "NEAR", "NEAR")
        case .limitOrder(sell: true, coin: "SOL", on: "solana", price: _, amount: let asked, usdcOn: _, days: _) where !inChain:
            return lacks(solana?.sol, asked, "Solana", "SOL")
        case .jupiterLimit(sell: false, asset: _, price: _, amount: let asked, days: _) where !inChain:
            return lacks(solana?.usdc, asked, "Solana")
        case .jupiterLimit(sell: true, asset: let a, price: _, amount: let asked, days: _) where !inChain && a == SpotAsset.all[0]:
            return lacks(solana?.sol, asked, "Solana", "SOL")
        case .usdt(let net, _, let asked, _) where !inChain:
            return lacks(heldUSDT(net), asked, WalletCommand.placeName(net), "USDT")
        // A buy that names where its money comes from («с арбитрума») pays from there or not at all: said before the card.
        case .buyOn(_, _, let asked?, let from?) where !inChain && from != "solana":
            return lacks(usdc(on: from), asked, WalletCommand.placeName(from), from == "robinhood" ? "USDG" : "USDC")
        case .hlp(deposit: false, amount: let asked):
            if let until = hlp.lockedUntil, until > Date(), hlp.equity > 0 {
                return say("HLP is locked until \(Fmt.date(until)): Hyperliquid lets deposits out 4 days after they go in.",
                           "HLP заблокирован до \(Fmt.date(until)): Hyperliquid выпускает депозит через 4 дня после внесения.")
            }
            return lacks(hlp.equity, asked, "HLP")
        case .lendDeposit("USDC", let asked?), .kamino(deposit: true, symbol: "USDC", amount: let asked?): return lacks(solana?.usdc, asked, "Solana")
        // Backpack's stocks put up on Kamino come from the wallet; a repay pays from its USDC on Solana.
        case .kamino(deposit: true, symbol: let s, amount: let asked?) where WalletCommand.kaminoStockMints[s] != nil:
            return lacks(heldOnSolana(s), asked, "Solana", s)
        case .kaminoBorrow(_, against: let s?, adding: let asked?) where !inChain: return lacks(heldOnSolana(s), asked, "Solana", s)
        // Against SOL with none up on Kamino's main market: how much to put up, from the wallet's SOL.
        case .kaminoBorrow(let usdc, against: .some("SOL"), adding: nil) where !inChain:
            guard let sol = solana?.sol, kaminoLoanRead, !kaminoDeposits.contains(where: { $0.coin == "SOL" && $0.usd > 0 }) else { return nil }
            return solLoanWay(usdc ?? 1, sol: sol)
        // A loan with nothing put up yet, on a stock named or none: the way to put one up, or to get it, before any card.
        case .kaminoBorrow(let usdc, against: let named, adding: nil) where !inChain && named.map { WalletCommand.kaminoStockMints[$0] != nil } ?? true:
            // None named borrows on the main market too, against SOL put up there.
            guard solana != nil, kaminoLoanRead, (kaminoLoan?.depositUSD ?? 0) <= 0,
                  named != nil || !kaminoDeposits.contains(where: { $0.coin == "SOL" && $0.usd > 0 }) else { return nil }
            // Unnamed: the Backpack stock the wallet holds, else SOL when there's some, else SpaceX's for the example.
            let stockHeld = WalletCommand.kaminoStocks.first { (heldOnSolana($0) ?? 0) > 0 }
            if named == nil, stockHeld == nil, let sol = solana?.sol, sol > Decimal(string: "0.06")!, let way = solLoanWay(usdc ?? 1, sol: sol) { return way }
            let s = named ?? stockHeld ?? "SPCX"
            let held = heldOnSolana(s) ?? 0, n = Fmt.num(held, maxFraction: 6), x = usdc.map { Fmt.num($0) } ?? "1"
            return held > 0
                ? say("Nothing is up on Kamino's Backpack market yet. The wallet has \(n) \(s): «borrow \(x) USDC on kamino against \(n) \(s)» puts it up and borrows in one go.",
                      "На рынке Backpack в Kamino пока ничего не заложено. В кошельке \(n) \(s): «borrow \(x) USDC on kamino against \(n) \(s)» заложит их и займёт за один раз.")
                : say("There's no \(s) on Kamino or in the wallet. Buy it first — «buy \(s) on solana for 5 USDC» — then borrow against it.",
                      "\(s) нет ни в Kamino, ни в кошельке. Сначала купи — «купи \(s) на солане на 5 USDC», — потом займи под него.")
        case .kaminoRepay(let asked, _) where !inChain:
            if solana != nil, kaminoLoanRead, (kaminoLoan?.debtUSD ?? 0) <= 0, kamino <= 0 {
                return say("No USDC debt on Kamino — nothing to pay back.", "Долга в USDC на Kamino нет — возвращать нечего.")
            }
            return lacks(solana?.usdc, asked, "Solana")
        // All of it goes in at once, and Jupiter starts at 100: «say less» would only meet its minimum.
        case .jupiterDCA(_, let asked?, _, _):
            if let have = solana?.usdc, asked > have {
                return have < WalletCommand.jupiterDCAMinimum
                    ? say("Only \(Fmt.num(have)) USDC is on Solana, and Jupiter's DCA starts at 100 — all of it goes in at once. Top up Solana first.",
                          "На Solana только \(Fmt.num(have)) USDC, а DCA у Jupiter — от 100, и вся сумма вносится сразу. Сначала пополни Solana.")
                    : say("Only \(Fmt.num(have)) USDC is on Solana, and the DCA puts all \(Fmt.num(asked)) in at once. Say up to \(Fmt.num(have)).",
                          "На Solana только \(Fmt.num(have)) USDC, а DCA вносит все \(Fmt.num(asked)) сразу. Назови сумму до \(Fmt.num(have)).")
            }
            if let sol = solana?.sol, sol < Decimal(string: "0.007")! {
                return say("The DCA's order account takes ≈ 0.006 SOL of rent, back when it ends. Solana has \(Fmt.num(sol, maxFraction: 4)) SOL.",
                           "Аккаунт ордера DCA берёт ≈ 0.006 SOL залога (вернётся в конце), а на Solana \(Fmt.num(sol, maxFraction: 4)) SOL.")
            }
            return nil
        // «move 100 USDC to arbitrum» read as from Solana, where 1.69 lay: said before the card, with where the money is.
        case .solanaTo(_, let asked?) where !inChain:
            guard let why = lacks(solana?.usdc, asked, "Solana") else { return nil }
            guard let net = EVMNetwork.funding(asked, held: { self.usdc(on: $0) }) else { return why }
            return why + say(" \(net.name) has \(Fmt.num(usdc(on: net.key) ?? 0)) USDC: say «from \(net.name)» to move it from there.",
                             " На \(net.name) — \(Fmt.num(usdc(on: net.key) ?? 0)) USDC: скажи «с \(net.name)», чтобы перевести оттуда.")
        case .lendDeposit("SOL", let asked?), .kamino(deposit: true, symbol: "SOL", amount: let asked?), .stake(let asked?):
            return lacks(solana?.sol, asked, "Solana", "SOL")
        case .sell(let a, let asked) where a.resolved:
            // «продай весь мой JUP» with none made a card that could only fail at the swap.
            guard let s = solana else { return nil }
            let have = a.symbol == "SOL" ? s.sol : s.tokens.first { $0.contract == a.mint }?.amount ?? 0
            if have <= 0 {
                return say("There’s no \(a.symbol) on Solana to sell — nothing was prepared.", "На Solana нет \(a.symbol) — продавать нечего, ничего не готовлю.")
            }
            return lacks(have, asked, "Solana", a.symbol)
        case .sweepDust(let under):
            guard dustTokens(under: under).isEmpty else { return nil }
            return say("No verified token worth $0.20 to \(Fmt.usd(under ?? 5)) on Base, Arbitrum or Polygon — no dust to sweep, nothing was prepared.",
                       "На Base, Arbitrum и Polygon нет проверенных токенов от $0.20 до \(Fmt.usd(under ?? 5)) — пыли нет, ничего не готовлю.")
        case .sellNear(let asked, _):
            // What a sale keeps on the account while it is sent: storage and prepaid gas (sellNearRoute, intentDepositOverhead).
            let sellable = max(0, near - Decimal(string: "0.09")!)
            let amount = asked ?? sellable
            guard amount < Decimal(string: "0.05")! || amount > sellable else { return nil }
            return "You have \(Fmt.num(near, maxFraction: 4)) NEAR. A sale needs at least 0.05 NEAR, and ≈ 0.09 NEAR stays on the account for storage and gas while it is sent, so \(sellable < Decimal(string: "0.05")! ? "there is nothing to sell now" : "at most \(Fmt.num(sellable, maxFraction: 4)) NEAR can be sold")."
        case .bumpBitcoin(let id, let rate):
            // A rate said in words: above the send's own, at most what the signer signs.
            if let rate, let w = id.flatMap({ id in bitcoinBumpable.first { $0.id == id } }), rate <= w.rate || rate > BitcoinSpend.maxFeeRate {
                return say("Speed it up at more than its own \(w.rate) sat/vB and at most \(BitcoinSpend.maxFeeRate).",
                           "Ускорить можно ставкой выше его \(w.rate) сат/vB и не больше \(BitcoinSpend.maxFeeRate).")
            }
            if let id, !bitcoinBumpable.contains(where: { $0.id == id }) {
                if bitcoinWaiting.contains(where: { $0.spends.contains(id) }) {
                    return say("A later send spends this one's change: speeding this one up would cancel that one. Speed up the later send instead: miners take both for its fee.",
                               "Следующий перевод тратит сдачу этого: ускорение этого отменило бы тот. Ускорь следующий: майнеры возьмут оба ради его комиссии.")
                }
                return bitcoinWaiting.contains(where: { $0.id == id })
                    ? say("That send has no change to pay a higher fee from, so it can't be sped up.", "У этого перевода нет сдачи, из которой взять комиссию выше, поэтому ускорить его нельзя.")
                    : say("That bitcoin send isn't waiting any more: it's in a block, or gone. Nothing to speed up.", "Этот перевод биткоина больше не ждёт: он уже в блоке или пропал. Ускорять нечего.")
            }
            return bitcoinBumpable.isEmpty ? say("No bitcoin send of yours that can be sped up is waiting for a block.",
                                                 "Ни один твой перевод биткоина, который можно ускорить, не ждёт блока.") : nil
        case .sellBitcoin(let asked):
            // Only confirmed coins are spent, and 1Click takes no less than its minimum: said before a card that could only fail.
            let confirmed = bitcoinSpendable, least = Decimal(WalletCommand.bitcoinSaleMinimum) / 100_000_000
            let amount = asked ?? confirmed
            guard amount < least || amount > confirmed else { return nil }
            let have = Fmt.num(confirmed, maxFraction: 8), min = BitcoinAccount.btc(WalletCommand.bitcoinSaleMinimum)
            // Bitcoin still on its way: when it can be sold, not a «0 BTC» that reads as none.
            if bitcoinSats.pending > 0, bitcoinSats.spendable == bitcoinSats.confirmed, confirmed + Decimal(bitcoinSats.pending) / 100_000_000 >= max(amount, least) {
                let coming = BitcoinAccount.btc(UInt64(bitcoinSats.pending))
                return say("\(coming) BTC isn't confirmed yet: sell it after its first confirmation, in about 10–30 minutes.",
                           "\(coming) BTC ещё не подтверждён: продать можно после первого подтверждения, через 10–30 минут.")
            }
            // Coins a waiting send already took: said, so «0 BTC» doesn't read as the bitcoin gone.
            if bitcoinSats.spendable < bitcoinSats.confirmed {
                return say("Your bitcoin is in a send still waiting for its confirmation: \(have) BTC can be sold now. Nothing was prepared.",
                           "Твой биткоин в отправке, которая ещё ждёт подтверждения: продать сейчас можно \(have) BTC. Ничего не готовлю.")
            }
            return say("Your Bitcoin address has \(have) BTC confirmed. A sale needs at least \(min) BTC, so \(confirmed < least ? "there is nothing to sell now" : "at most \(have) BTC can be sold"). Nothing was prepared.",
                       "На твоём биткоин-адресе подтверждено \(have) BTC. Продать можно от \(min) BTC, поэтому \(confirmed < least ? "продавать пока нечего" : "продать можно не больше \(have) BTC"). Ничего не готовлю.")
        default:
            return nil
        }
    }

    /// What «sweep dust» sells: the verified tokens (a market list prices them) on Base, Arbitrum and Polygon worth from
    /// $0.20 up to `under` (nil = $5), the most first; the network's own coin stays, it's gas.
    func dustTokens(under: Decimal?) -> [Executor.Dust] {
        holdings.filter { Executor.dustNetworks.contains($0.chain) && $0.verified && !$0.native && $0.contract != "native" }
            .compactMap { h in
                h.usd.flatMap { u in u >= Decimal(string: "0.2")! && u < (under ?? 5) ? Executor.Dust(chain: h.chain, contract: h.contract, symbol: h.symbol, usd: u) : nil }
            }
            .sorted { $0.usd > $1.usd }
    }

    /// Whether the command went through. `quiet`: a guardian's try again, whose failure was already said once.
    @discardableResult
    func manage(_ command: PositionCommand, coin: String, quiet: Bool = false) async -> Bool {
        if let missing = missingTradingKey { if !quiet { reply(missing) }; return false }
        updateActivity { a in
            a.coin = coin
            if a.title == nil { a.title = "\(IntentParser.pretty(coin)): \(Self.describe(command))" }
            if a.bubbles.isEmpty { a.bubbles = [ActivityBubble(kind: "position", label: "Position · Hyperliquid", title: Self.describe(command), asset: coin)] }
        }
        guard let wallet = signerWallet else {
            reply("Managing a position works in the app once the key is in secure storage.")
            return false
        }
        if case .trail = command, !positions.contains(where: { $0.coin == coin }) {
            reply("There is no open \(IntentParser.pretty(coin)) position to trail.")
            return false
        }
        // As in move(): only what this call set is reset, so a stop moved during a running move leaves that move's board.
        let ownsExecuting = !executing
        if ownsExecuting { executing = true }
        // A close keeps its card on the canvas while it goes through, then leaves it as Done or Failed: nothing vanishes.
        let shown = if case .close(let share) = command { closeRoute(share, coin: coin) } else { nil as (title: String, steps: [ActivityBubble])? }
        defer {   // the board first: `executing` going false starts a chain's next step
            if shown != nil { runningAction = nil }
            if ownsExecuting { executing = false }
        }
        if let shown { runningAction = (shown.title, shown.steps, [], Date()) }
        var ok = true, unknown = false
        let started = Date()
        do { _ = try await executor(wallet).manage(command, asset: coin, policy: policy, equity: equity) } catch {
            ok = false
            // As in move(): an order this action signed with no outcome in the journal (its reply lost) may be on the
            // exchange. «Failed» had the model say the close didn't go through and offer the way that would work as
            // cards, and that card closed a share of what was left (the 2026-11-18 audit). The executor journals every
            // Hyperliquid action as signed before it posts it (Executor.send), so the journal answers.
            let sent = unsettled(since: started)
            unknown = !sent.isEmpty
            if !quiet {
                reply(Self.stopped(error.localizedDescription, sent: sent, failed: say("Failed: ", "Не вышло: "), in: replyLanguage))
                if sent.isEmpty { noteFailure(shown?.title ?? "\(command) on \(IntentParser.pretty(coin))", error) }
            }
        }
        // The exchange trails it now: the app's own trailing for this coin would only move the fixed stop after it.
        if ok, case .trail = command, exitRules[coin]?.trailingPct != nil { exitRules[coin]?.trailingPct = nil }
        // A whole close of ours went through: its fill is no stop or take «outside ihatecrypto» (PositionGuardian).
        if ok, case .close(let share) = command, share >= 1 { closedByUs[coin] = Date() }
        if let shown {
            runningAction = nil
            finishedAction = (shown.title, CanvasOutcome(at: Date(), ok: ok, unknown: unknown ? true : nil), shown.steps)
            saveCanvas()
        }
        await refresh()
        return ok
    }

    /// A part of a position worth under Hyperliquid's $10 minimum can't be closed: said before any card, with closing it
    /// all as a card. True when it was said.
    func closeTooSmall(_ share: Decimal, coin: String, note: String? = nil) -> Bool {
        guard let p = positions.first(where: { $0.coin == coin }), let m = markets[coin],
              Executor.partialCloseRefusal(position: p.size, fraction: share, mark: m.markPx, szDecimals: m.szDecimals, asset: coin) != nil else { return false }
        let name = IntentParser.pretty(coin), part = Fmt.usd(abs(p.size) * share * m.markPx), whole = Fmt.usd(abs(p.size) * m.markPx)
        reply(say("Closing \(Fmt.pct(share * 100)) of \(name) is \(part): Hyperliquid won't take a close under $10. Close it all, \(whole), or a share worth $10 or more.",
                  "\(Fmt.pct(share * 100)) позиции \(name) — это \(part): Hyperliquid не берёт закрытие меньше $10. Закрой её целиком, \(whole), или долю от $10."), note: note)
        offerCards([ChatRouter.Option(title: say("Close it all · \(whole)", "Закрыть всё · \(whole)"),
                                      comment: say("At the market, the stop and take-profit go with it", "По рынку, стоп и тейк уходят вместе с ней"),
                                      command: "close \(coin.hasPrefix("xyz:") ? String(coin.dropFirst(4)) : coin)", recommended: true)])
        return true
    }

    /// The chat's «lock»: the next signature asks for Touch ID, and orders stop going through the trading key.
    func lockSigner() async {
        guard SignerClient.isAvailable else { return }
        let ok = (try? await SignerClient().send(.lock))?.ok ?? false
        await loadSigner()
        AppLock.shared.lock()
        reply(ok ? "🔒 Locked. The next signature asks for \(Presence.name), and the trading key is paused — resume it in Settings › Wallet, or say «resume the trading key»."
                 : "Couldn’t reach the signing process to lock it.")
    }

    /// Takes back the approval of ihatecrypto's fee (the signer asks first). The next trade confirmed asks for it again.
    func revokeFee() async {
        guard let wallet = signerWallet else { return }
        executing = true
        defer { executing = false }
        do {
            try await executor(wallet).setFeeApproval(false)
            reply("ihatecrypto's fee approval is taken back. New orders go without it, and stops and take-profits already on the exchange keep it until they fill or move. The next Hyperliquid trade you confirm asks for it again.")
        } catch {
            reply("The fee approval stayed: \(error.localizedDescription)")
        }
        await loadFeeApproval()
    }

    /// Before 0.7.0 an OpenRouter key on this Mac made the second check send texts there by itself; since a8ea990 only
    /// when the user turns it on. Whoever had that hears it once, with the switch as a card (the 2026-10-22 review).
    func noteSecondCheckChange() {
        let d = UserDefaults.standard
        guard d.object(forKey: "jevOpenRouter") == nil, !d.bool(forKey: "jevOpenRouterNoted"), jevScreening, providerID != "openrouter",
              openRouterKey != nil, (d.string(forKey: "onboardingStep") ?? "").isEmpty, liveSteps == nil else { return }
        d.set(true, forKey: "jevOpenRouterNoted")
        reply(say("The second check no longer sends your texts to OpenRouter by itself: your chat's model reads each command and plan twice. To have OpenRouter's model check them too, as before, turn it on — Settings › Second check has the same switch.",
                  "Вторая проверка больше не отправляет тексты в OpenRouter сама: каждую команду и план дважды читает модель чата. Чтобы, как раньше, их проверяла ещё и модель OpenRouter, включи её — тот же переключатель есть в Settings › Second check."))
        offerCards([
            ChatRouter.Option(title: say("Use OpenRouter for the second check", "Проверять ещё и через OpenRouter"),
                              comment: say("It receives your messages, lookups and plans", "Туда уйдут сообщения, найденное и планы"), command: Self.jevOpenRouterOn),
            ChatRouter.Option(title: say("Keep it on the chat's model", "Оставить модель чата"), comment: "Settings › Second check", command: Self.jevOpenRouterOff),
        ])
    }

    /// Hyperliquid's first money on this wallet (a move, a trade's bridge, a deposit from outside): its trading key can be
    /// approved now, so the chat offers it, once per address. Nothing signs until the card is picked and Touch ID says so.
    func offerTradingKey() {
        guard !agentActive, agentAddress == nil, let evm = signerWallet?.evm, evm.lowercased() == hlAddress.lowercased(),
              let hl, hl.accountValue + hl.spotUSDC > 0, (UserDefaults.standard.string(forKey: "onboardingStep") ?? "").isEmpty,
              liveSteps == nil, pendingAction == nil, !executing, !busy else { return }
        let key = "tradingKeyOffered-" + evm.lowercased()
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        reply(say("Hyperliquid is open on this wallet. Turn on its trading key? Orders, stops and closes then go without \(ledgerActive ? "the Ledger's buttons" : Presence.name) — new positions for 7 days, then one \(Presence.short) renews them. The key can't withdraw.",
                  "Hyperliquid на этом кошельке открыт. Включить торговый ключ? Тогда ордера, стопы и закрытия идут без \(ledgerActive ? "кнопок Ledger" : Presence.ruGen) — новые позиции 7 дней, потом одно подтверждение продлевает. Вывести деньги ключ не может."))
        offerCards([
            ChatRouter.Option(title: say("Turn on the trading key", "Включить торговый ключ"),
                              comment: say("One \(ledgerActive ? "approval on the Ledger" : Presence.name), it can't withdraw", "Одно подтверждение \(ledgerActive ? "на Ledger" : Presence.ruIns), вывести не может"),
                              command: Self.tradingKeyOn, recommended: true),
            ChatRouter.Option(title: say("Not now", "Не сейчас"), comment: "Settings › Wallet › Hyperliquid", command: Self.tradingKeyLater),
        ])
    }

    /// Turns the paused trading key back on; the signer asks for Touch ID first.
    func resumeTradingKey() async {
        do {
            let r = try await SignerClient().send(ledgerActive ? .setLedgerAgentActive(owner: hlAddress, active: true) : .setAgentActive(true))
            await loadSigner()
            reply(r.ok && r.agentActive == true ? "Trading key on again for 7 days: orders skip \(Presence.name), withdrawals still need it." : "The trading key stayed off.")
        } catch {
            reply("The trading key stayed off: \(error.localizedDescription)")
        }
    }

    /// The signer makes an agent key and signs its approval with the main key; the approval goes to Hyperliquid,
    /// and only when the exchange accepts it do orders switch to the agent.
    func enableAgent() async {
        // Hyperliquid refuses a key for an account that has never had a deposit: say what opens it, and offer the way,
        // before Touch ID or the Ledger (the owner, 2026-10-23: «давайте пополним… хотя бы 1 доллар и минимальная ставка 10»).
        if let evm = signerWallet?.evm, (try? await Hyperliquid.isNewAccount(evm)) == true {
            reply(say("Hyperliquid isn't open on this wallet yet. It opens with the first USDC that lands there: about $1 of it pays the opening fee, and the smallest order is $10, so bring at least $11. Then the trading key turns on with one \(ledgerActive ? "approval on the Ledger" : Presence.name).",
                      "Hyperliquid на этом кошельке ещё не открыт. Он открывается первыми USDC, которые туда придут: около $1 уходит на открытие, а самый маленький ордер — $10, так что нужно хотя бы $11. После этого торговый ключ включается одним подтверждением \(ledgerActive ? "на Ledger" : Presence.ruIns)."))
            let canMove = (solana?.usdc ?? 0) >= 11
            offerCards((canMove ? [ChatRouter.Option(title: say("Move 11 USDC to Hyperliquid", "Перевести 11 USDC на Hyperliquid"),
                                                     comment: say("From Solana, the card waits for your Confirm", "С Solana, карточка ждёт Confirm"),
                                                     command: "move 11 USDC from Solana to Hyperliquid", recommended: true)] : [])
                       + [ChatRouter.Option(title: say("Top up ihatecrypto", "Пополнить ihatecrypto"),
                                            comment: say("From a browser wallet, your phone or an exchange", "Из кошелька в браузере, с телефона или с биржи"),
                                            command: WalletCommand.receive.summary, recommended: !canMove)])
            return
        }
        if ledgerActive { await enableLedgerAgent(); return }
        executing = true
        defer { executing = false }
        do {
            let answer = try await SignerClient().send(.enableAgent)
            guard answer.ok, let action = answer.action, let signature = answer.signature, let nonce = answer.nonce, let agent = answer.agentAddress else {
                throw GuardStop(XPCTradeSigner.reason(answer))
            }
            let result = HLReply.parse(try await HLExchange.send(action: action, nonce: nonce, signature: signature, mainnet: true))
            guard !result.isError else { throw ExecutionError("Hyperliquid rejected the agent: \(result).") }
            _ = try await SignerClient().send(.setAgentActive(true))
            await loadSigner()
            reply("Trading key on: \(agent.prefix(10))…. Orders, stops and closes now skip \(Presence.name). This key can't withdraw money — withdrawals still go through the main key.")
        } catch {
            reply("Trading key not turned on: \(error.localizedDescription)")
        }
    }

    /// Due regular purchases, one run each; the next date moves on even after a failure, so it does not retry in a loop.
    func runSchedules() async {
        guard let wallet = signerWallet, !executing else { return }
        // ponytail: a buy due while paused runs at once when switched back on; advance it on resume if that bothers.
        // By symbol (one schedule each), found again after every await: «stop recurring buys» or a wallet switch during a
        // buy's Touch ID changes the list, and an index kept across it crashed.
        func find(_ symbol: String) -> Int? {
            guard signerWallet?.solana == wallet.solana else { return nil }
            return schedules.firstIndex { $0.symbol == symbol }
        }
        for symbol in schedules.filter({ $0.next <= Date() && $0.paused != true }).map(\.symbol) {
            guard !schedulePaused, let index = find(symbol), schedules[index].next <= Date(), schedules[index].paused != true,
                  let asset = schedules[index].asset else { continue }
            // Jupiter or Solana switched off: this run is skipped, the schedule stays.
            if let off = Modules.current.refusal(.jupiter, ru: modulesRussian) {
                advanceSchedule(index)
                notify(.moves, say("Scheduled \(asset.symbol) buy skipped", "Регулярная покупка \(asset.symbol) пропущена"), off, schedule: "buy:\(asset.symbol)", failed: true)
                continue
            }
            // On a Ledger a purchase needs the device and the person: while it's away the run stays due and says so once;
            // when it's back, the buy runs and asks for its approval there.
            if ledgerActive, !(await ledgerReachable()) {
                if ledgerWaitNotified.insert(asset.symbol).inserted {
                    notify(.signature, say("Scheduled \(asset.symbol) buy waits for your Ledger", "Регулярная покупка \(asset.symbol) ждёт Ledger"),
                           say("Connect and unlock the Ledger: the buy runs then and asks you to approve it on the device.",
                               "Подключи и разблокируй Ledger: покупка запустится и попросит подтверждение на устройстве."), schedule: "buy:\(asset.symbol)")
                }
                continue
            }
            ledgerWaitNotified.remove(asset.symbol)
            // A move the user started meanwhile has the flag: this buy waits for the next round rather than share it.
            guard !executing, let index = find(symbol) else { continue }
            let usdc = schedules[index].usdc
            advanceSchedule(index)
            executing = true
            let waiting = Task { @MainActor [weak self] in
                try await Task.sleep(for: .seconds(4))
                guard let self, SignerActivity.shared.atDevice else { return }
                notify(.signature, say("Scheduled \(asset.symbol) buy", "Регулярная покупка \(asset.symbol)"),
                       ledgerActive ? say("Waiting for your Ledger — approve it on the device.", "Ждёт Ledger — подтверди на устройстве.")
                                    : AppLock.shared.codeSigns ? say("Waiting for your code — type it in ihatecrypto's chat field.", "Ждёт твой код — введи его в поле чата ihatecrypto.")
                                    : Presence.touchID ? say("Waiting for Touch ID — confirm it on the sensor.", "Ждёт Touch ID — подтверди на датчике.")
                                    : say("Waiting for your Mac password — type it when macOS asks.", "Ждёт пароль от Mac — введи его, когда macOS спросит."), record: false)
            }
            defer { waiting.cancel() }
            // Nobody may be at the Mac: a session the user opened for 5–30 minutes doesn't cover this buy, it asks again.
            if SignerClient.isAvailable { _ = try? await SignerClient().send(.endSession) }
            let started = Date()
            do {
                let line = try await executor(wallet).swap(asset, buy: true, amount: usdc, equity: equity)
                notify(.moves, say("\(asset.symbol) purchase", "Покупка \(asset.symbol)"), line, schedule: "buy:\(asset.symbol)")
            } catch {
                let nextRun = find(symbol).map { Fmt.date(schedules[$0].next) }
                let next = nextRun ?? "none, the schedule was stopped"
                // Sent with no outcome yet, as in a move of the user's own (unsettled): it may well have bought. «Purchase
                // failed» over it sent the user to buy the same again by hand (the 2026-11-18 audit).
                let unknown = Self.scheduledBuyUnknown(asset.symbol, error: error.localizedDescription, sent: unsettled(since: started), next: nextRun, in: replyLanguage)
                // Bought, then the read after it failed: a «purchase failed» notice sent the user to buy it again by hand.
                let went = unknown == nil ? wentThrough(since: started, then: error) : nil
                let text = unknown ?? went.map { "\($0) Next one: \(next)." } ?? "Scheduled \(asset.symbol) purchase failed: \(error.localizedDescription). Next one: \(next)."
                reply(text)
                notify(.moves, unknown != nil ? say("\(asset.symbol) purchase sent, status unknown", "Покупка \(asset.symbol) отправлена, статус неизвестен")
                       : went == nil ? say("\(asset.symbol) purchase failed", "Покупка \(asset.symbol) не прошла") : say("\(asset.symbol) purchase", "Покупка \(asset.symbol)"),
                       text, schedule: "buy:\(asset.symbol)", failed: went == nil && unknown == nil)
            }
            executing = false
        }
    }
}

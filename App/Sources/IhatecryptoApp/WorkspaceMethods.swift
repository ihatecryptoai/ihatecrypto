import AppKit
import SwiftUI
import DeFiJupiterLend
import DeFiKamino
import DeFiYields
import EVMChain
import ExecutionCore
import Foundation
import GuardJev
import HelperAPI
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import LLMCore
import Observation
import os
import Security
import SignerAPI
import TradeExecution
import TxGuard
import WalletCore

// Workspace's methods that hold no state of their own: the chat's routing and replies, the plan, holdings. Its stored
// properties stay in Workspace.swift.
extension Workspace {
    /// Sorts the tokens again when what they're made of changes; an unchanged list isn't assigned, so nothing redraws.
    func sortHoldings() {
        let stocks = Set((robinhood?.stocks ?? []).map { $0.address.lowercased() })
        let all = (solana?.tokens ?? []) + otherTokens.filter { !($0.chain == "robinhood" && stocks.contains($0.contract)) }
        if all != holdings { holdings = all }
        let shown = all.filter(tokenShown), tucked = all.filter { !tokenShown($0) }
        if shown != shownTokens { shownTokens = shown }
        if tucked != tuckedTokens { tuckedTokens = tucked }
    }

    /// A card waits for Confirm while the window isn't in front (the model took a few seconds and the user looked
    /// away): a notification says so. Read on the next turn of the run loop, when the card's text is set.
    func remindToConfirm(_ what: String? = nil) {
        Task { @MainActor in
            // A test through the debug API makes cards too: they don't call the user over.
            guard !NSApp.isActive, !SignerClient.untrusted else { return }
            notify(.confirm, say("Waiting for your Confirm", "Ждёт твоего Confirm"),
                   what ?? pendingText ?? say("A move is on the canvas.", "Действие на холсте."), record: false)
        }
    }

    /// «0,369 по 93,417 · стоп 96,033 · тейк 90,801 и 88,186»: size, entry and the exchange's trigger orders.
    func positionSummary(_ p: HyperliquidAccount.Position) -> String {
        let triggers = orders.filter { $0.coin == p.coin && $0.isTrigger }
        // The exchange's trailing stop («Trailing Stop Market») apart from the fixed one: its trigger follows the price.
        let trailing = triggers.first { ($0.orderType ?? "").contains("Trailing") }?.triggerPx
        let stop = triggers.first { ($0.orderType ?? "").contains("Stop") && !($0.orderType ?? "").contains("Trailing") }?.triggerPx
        // Nearest take first: a partial one fills before the full one.
        let takes = triggers.filter { ($0.orderType ?? "").contains("Take") }.compactMap(\.triggerPx)
            .sorted { p.size > 0 ? $0 < $1 : $0 > $1 }
        return "\(Fmt.num(abs(p.size), maxFraction: 6)) at \(Fmt.price(p.entry)) · stop \(stop.map(Fmt.price) ?? "none")"
            + (trailing.map { " · trailing \(Fmt.price($0))" } ?? "")
            + (takes.isEmpty ? "" : " · take " + takes.map(Fmt.price).joined(separator: " and "))
    }

    /// Robinhood Chain at our EVM address: USDG, ETH for gas, the Stock Tokens bought through ihatecrypto (StocksUI.swift).
    /// A tuple isn't Equatable, so @Observable would redraw on every refresh's assignment: the setter skips an unchanged one.
    var robinhood: (usdg: Decimal, eth: Decimal, stocks: [StockHolding])? {
        get { robinhoodRead }
        set {
            if let n = newValue, let o = robinhoodRead, n == o { return }
            if newValue == nil, robinhoodRead == nil { return }
            robinhoodRead = newValue
        }
    }

    var openRouterKey: String? {
        _ = credentialVersion
        if case .apiKey(let key)? = Keychain.load("openrouter") { return key }
        // A debug build takes it from the environment too, as WalletCheck's jev-screen does: the Dev copy has its own
        // model logins and no OpenRouter one, so the second check runs there without a sign-in in the browser
        // (`open --env OPENROUTER_API_KEY=… "ihatecrypto Dev.app"`).
        #if DEBUG
        if let key = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !key.isEmpty { return key }
        #endif
        return nil
    }

    /// What the wallet holds of each Hyperliquid market's coin (Hedge.spot): SOL and ETH as the networks report them,
    /// tokens priced like their market. nil until a balance is read; a network not read yet counts as nothing, which can
    /// only make a hedge smaller.
    var spotHoldings: [String: Decimal]? {
        guard solana != nil || base != nil || robinhood != nil || !holdings.isEmpty else { return nil }
        var held: [(symbol: String, amount: Decimal, price: Decimal?)] = [("SOL", solana?.sol ?? 0, nil), ("ETH", base?.eth ?? 0, nil),
                                                                          ("ETH", robinhood?.eth ?? 0, nil)]
        held += holdings.map { ($0.symbol, $0.amount, $0.price ?? 0) } + (robinhood?.stocks ?? []).map { ($0.symbol, $0.amount, $0.price ?? 0) }
        return Hedge.spot(held, marks: markets.mapValues(\.markPx))
    }

    var blocks: [Block] {
        var live = Live()
        live.equity = equity
        live.policy = policy
        live.openRisk = HyperliquidAccount.riskAtStops(positions: positions, orders: orders, spot: shortsCovered)
        live.spot = intent.isHedge ? spotHoldings.map { $0[intent.asset] ?? 0 } : nil
        live.solanaAddressSet = AddressCheck.isSolana(solanaAddress)
        live.solanaUSDC = solana?.usdc
        live.hlAddressSet = AddressCheck.isEVM(hlAddress)
        // A HIP-3 market can use what is free on its own exchange as well as the main balance.
        live.hlWithdrawable = hl.map { $0.withdrawable + (market?.dex.flatMap { dexBalances[$0]?.withdrawable } ?? 0) }
        live.marketsLoaded = !markets.isEmpty
        live.market = market
        live.quote = quote
        live.from = fundingNet.map { ($0.name, usdc(on: $0.key) ?? 0) }
        let key = BlocksKey(intent: intent, live: live)
        if let memo = blocksMemo, memo.key == key { return memo.blocks }
        let (resolvedIntent, notes) = resolved
        live.notes = notes
        let b = Plan.blocks(resolvedIntent, evaluation, live)
        blocksMemo = (key, b)
        return b
    }

    func planned() -> (resolved: (intent: TradeIntent, notes: [String]), evaluation: Evaluation) {
        let spot = intent.isHedge ? spotHoldings.map { $0[intent.asset] ?? 0 } : nil
        let inputs = PlanInputs(intent: intent, market: market, equity: equity, policy: policy, spot: spot)
        if let memo = planMemo, memo.inputs == inputs { return (memo.resolved, memo.evaluation) }
        let r = Plan.resolve(inputs.intent, market: inputs.market, equity: inputs.equity, policy: inputs.policy, spot: spot)
        let e = Plan.evaluate(r.intent, market: inputs.market)
        planMemo = (inputs, r, e)
        return (r, e)
    }

    /// The message with each address already saved in Addresses written as its name, when it asks to send: a saved
    /// address was confirmed on its card, so writing it is the same as writing the name. On several networks, the one the
    /// message names («по эфир сети») wins.
    func savedNames(in text: String) -> String {
        let found = InjectionHeuristics.findings(text)
        guard found.transferVerb else { return text }
        let want = AddressBookCommand.network(text.lowercased())
        return found.addresses.reduce(text) { out, address in
            let saved = addressBook.filter { address.hasPrefix("0x") ? $0.address.lowercased() == address.lowercased() : $0.address == address }
            guard let entry = saved.first(where: { $0.network.rawValue == want }) ?? saved.first else { return out }
            return out.replacingOccurrences(of: address, with: entry.name)
        }
    }

    /// Which position a position command is about. Never a guess: the asset the message names, else the plan's asset
    /// if it has a position, else the only position when no plan is on screen. nil means ask.
    func targetCoin(for text: String) -> String? {
        // A TWAP the app started is one too, with its position flat («cancel the TWAP» after its stop fired).
        let open = Set(positions.map(\.coin) + (pendingEntry.map { [$0.coin] } ?? []) + exitRules.filter { $0.value.twapId != nil }.map(\.key))
        if let named = IntentParser.namedAsset(text, markets: Set(markets.keys)) { return open.contains(named) ? named : nil }
        if intent != TradeIntent(), open.contains(intent.asset) { return intent.asset }
        if intent == TradeIntent(), open.count == 1 { return open.first }
        return nil
    }

    /// A take-profit style picked on the canvas.
    func chooseTake(_ style: TakeStyle) async {
        let before = intent
        intent = style.apply(to: intent)
        takeChoices = nil
        let changes = intent.changes(from: before)
        await refreshQuote()
        reply(say("Take: ", "Тейк: ") + style.title.lowercased() + (changes.isEmpty ? "." : " — " + changes.joined(separator: ", ") + ".") + outcomeLine)
        startPlanReview()
    }

    /// The model can't be reached: what reads the same without it still shows — a token, a chart, P/L. Anything that could
    /// move money waits for a model: a keyword guess about money is worse than a question.
    func readWithoutModel(_ text: String) async -> Bool {
        if let command = TokenCommand.parse(text) { await tokenCommand(command); return true }
        if let command = ChartCommand.parse(text, markets: Set(markets.keys)) { await chartCommand(command); return true }
        if let command = PnLCommand.parse(text, markets: pnlNames) { await showPnL(command); return true }
        // «покажи чарт spx6900»: a Solana token by its ticker or name, Jupiter-verified only.
        if let word = text.lowercased().firstMatch(of: /(?:charts?|график\w*|чарт\w*|show|покажи)\s+(?:(?:the|token|токен\w*|чарт\w*|график\w*)\s+)*\$?([a-z][a-z0-9]{1,15})\b/)?.1,
           let mint = try? await TokenResearch.solanaMint(symbol: String(word)) {
            await tokenCommand(.show(address: mint, chain: "solana"))
            return true
        }
        return false
    }

    /// The model's reading of the message (ChatRouter) — the only reading while a model is connected: keywords guess,
    /// and a wrong guess about money is worse than a question. The model is asked twice; if it still can't be reached,
    /// nothing is done and the chat says so.
    /// `said`: the user's own words when `text` is ihatecrypto telling the model how its last step went (`continueAgent`);
    /// addresses still count only from them. `round`: how many steps of their request the model has taken.
    /// `typed`: the user's words alone, when what they attached goes before them in `text`.
    func routeWithModel(_ text: String, client: any LLMClient, before: TradeIntent, offered: [ChatRouter.Option] = [], typed: String? = nil,
                        said: String? = nil, round: Int = 0) async {
        busy = true
        stopRequested = false
        var reading: ChatRouter.Reading?
        var failure = "", unreadable = false
        // The person's own words, for the rules that take an address only from them: not a line they didn't type
        // (Message.ownWords), and none where the caller says there are none (a check, a failure being explained).
        let theirs = said?.isEmpty == true ? "" : Message.ownWords(of: said ?? text, in: messages)
        let context = routerContext(offered: offered, messageShown: said == nil)
        // The model's lookups run here, on this canvas's data; the chat shows which one is under way.
        let lookup: @Sendable (ChatRouter.Lookup) async -> String = { [weak self] l in await self?.screenedLookup(l) ?? "" }
        // A second reader of every command: Jev when OpenRouter is connected, else the model reading it again.
        let key = jevScreening ? jevKey : nil, recent = context.recent, model = model, known = Set(markets.keys), language = replyLanguage
        @Sendable func modelReading(_ command: String) async -> (answered: Bool, why: String?) {
            do { return (true, try await ChatRouter.verify(text, command: command, context: context, client: client, model: model, markets: known)) } catch { return (false, nil) }
        }
        // What a follow-up is about: the plan, the blocks with a card waiting for Confirm among them, the cards offered.
        let seen = (context.plan.map { ["plan on the canvas: " + $0] } ?? []) + context.canvas
            + (context.offered.isEmpty ? [] : ["cards offered after the last reply: " + context.offered.joined(separator: "; ")])
        @Sendable func classifierReading(_ command: String) async -> JevReview? {
            guard let key else { return nil }
            return try? await JevReviewer.reading(message: text, recent: recent, canvas: seen, command: command, forms: ChatRouter.forms(for: command), apiKey: key)
        }
        // Both at once. The model's reading decides and says what differs. The OpenRouter classifier used to raise false
        // alarms on right commands with no reason given, so it counted only when the model couldn't answer; since
        // 2026-10-13 it is told what the forms mean and names what differs (JevReviewer.reading: no false alarm on 284
        // right commands), so it also stops a command the model passed when it is strongly against it. Neither answering
        // is no agreement: the command or the «yes» waits for the user.
        let unchecked = say("it couldn't run this time (no answer to it).", "в этот раз она не прошла — ответа не было.", "esta vez no se pudo hacer (no hubo respuesta).")
        @Sendable func secondReading(_ command: String) async -> String? {
            async let byModel = modelReading(command)
            async let other = classifierReading(command)
            let (m, review) = await (byModel, other)
            if let review { FileHandle.standardError.write(Data("ihatecrypto second check: «\(command)» \(review.label) \(review.confidence) model=\(m.answered ? (m.why ?? "ok") : "no answer")\n".utf8)) }
            if m.answered { return m.why ?? review.flatMap { $0.concern && $0.confidence >= JevReviewer.strongDoubt ? Self.doubtWords($0, in: language) : nil } }
            guard let review else { return unchecked }
            return review.concern ? Self.doubtWords(review, in: language) : nil
        }
        var check: (@Sendable (String) async -> String?)?
        if jevScreening { check = secondReading }
        let routeMarkets = markets.isEmpty ? nil : Set(markets.keys), checker = check
        let draft: @Sendable (String) -> Void = { [weak self] words in Task { @MainActor in self?.showDraft(words) } }
        for _ in 0..<2 where reading == nil && !stopRequested {
            do {
                // Before the markets load a trade can't be checked: the model's command goes through as it is.
                reading = try await modelCall {
                    try await ChatRouter.route(text, context: context, client: client, model: model, markets: routeMarkets, lookup: lookup, check: checker,
                                               draft: draft)
                }
            } catch {
                if stopRequested { break }
                failure = error.localizedDescription
                unreadable = error is ChatRouter.Unreadable
                FileHandle.standardError.write(Data("ihatecrypto router: \(error)\n".utf8))
                // In the system log too, where an app started from the Dock has no stderr: what a model answered that
                // couldn't be read (`log show --predicate 'subsystem == "app.ihatecrypto.mac" AND category == "router"'`).
                Self.routerLog.error("\(String(describing: error), privacy: .public)")
            }
        }
        busy = false
        agentStep = nil
        // Stop: the model was cut off; nothing it would have led to runs.
        if stopRequested {
            draftReply = nil
            if quietStop { quietStop = false } else {
                reply(say("Stopped — nothing ran. Write what you'd like instead.", "Остановил — ничего не запускал. Напиши, что сделать вместо этого."), note: model)
            }
            return
        }
        if let reading, !reading.lookups.isEmpty {
            updateActivity { $0.understood = "looked up " + reading.lookups.map { "\($0.tool) \($0.arg)" }.joined(separator: ", ") }
        }
        // The block the answer points to opens with it; the cards follow the reply.
        if let reading { await show(reading, userText: theirs) }
        defer { if let reading { offer(reading, userText: theirs) } }
        var note = reading.map { $0.lookups.isEmpty ? model : "\(model) · looked at \(Set($0.lookups.map(\.tool)).sorted().joined(separator: ", "))" } ?? model
        if let why = reading?.corrected, why != unchecked { note += " · corrected after a second reading" }
        // The second reader still disagrees after the model tried again, or couldn't be read: nothing runs, the user decides.
        if var r = reading, case .command(let c) = r.route, let doubt = r.doubt {
            r.options = [ChatRouter.Option(title: c, comment: doubt, command: c, recommended: true)]
            reading = r
            reply(say("I read that as “\(c)”, but a second reading doesn't confirm it: \(doubt) Nothing ran. If that’s what you meant, pick the card, otherwise say it another way.",
                      "Я понял это как «\(c)», но вторая проверка этого не подтверждает: \(doubt) Я ничего не запускал. Если ты это и имел в виду — выбери карточку, иначе скажи по-другому.",
                      "Lo entendí como «\(c)», pero la segunda verificación no lo confirma: \(doubt) No ejecuté nada. Si es lo que querías, elige la tarjeta, si no, dilo de otra forma."), note: note)
            return
        }
        // The model read an approval, but the second reading isn't sure: nothing is signed, the card keeps waiting.
        if reading?.route == .confirm, let doubt = reading?.doubt {
            reply(say("That reads like a yes, but the second check isn't sure: \(doubt) Nothing was signed. Press Confirm on the card if you meant it.",
                      "Похоже на «да», но вторая проверка не уверена: \(doubt) Я ничего не подписывал. Если ты это и имел в виду — нажми Confirm на карточке.",
                      "Parece un sí, pero la segunda verificación no está segura: \(doubt) No firmé nada. Si es lo que querías, pulsa Confirm en la tarjeta."), note: note)
            return
        }
        switch reading?.route {
        case .confirm?:
            // The model read an approval: only the button carries out a move, so the card keeps waiting for it. A number or
            // a change in the message («add another 300», which Apple's model once read as a yes) is said to be one.
            let said = typed ?? text
            if ChatWords.mayChange(said) {
                reply(say("That reads like a yes, but it has a number or a change in it, so nothing was signed and the card keeps waiting. If it's a change, say it as one («make it 800»), if not, press Confirm on the card.",
                          "Похоже на «да», но в сообщении есть число или изменение — я ничего не подписывал, карточка ждёт. Если это изменение, скажи его так («сделай 800»), если нет — нажми Confirm на карточке."), note: note)
            } else if pendingAction != nil || pendingAllocation != nil {
                reply(say("Press Confirm on the card to go ahead — a typed «yes» never moves money. The card keeps waiting.",
                          "Нажми Confirm на карточке — напечатанное «да» деньги не двигает. Карточка ждёт."), note: note)
            } else {
                reply(say("Nothing is waiting for a confirmation right now.", "Сейчас нечего подтверждать."), note: note)
            }
        case .cancel?:
            let waited = pendingAction != nil || pendingAllocation != nil
            dropWaiting()
            withAnimation(StudioView.spring) { allocationPreview = nil; rebalancePlan = nil }
            reply(waited ? say("Cancelled — nothing moved.", "Отменено — ничего не ушло.", "Cancelado: no se movió nada.")
                         : say("OK — nothing was waiting, nothing moved.", "Хорошо — ничего не ждало подтверждения, ничего не ушло."), note: note)
        case nil where unreadable:
            reply(say("\(model) answered, but not in a form ihatecrypto can read, so nothing ran. Say it another way, or pick another model above.",
                      "\(model) ответил, но не в том виде, который ihatecrypto может прочитать, поэтому ничего не запускал. Скажи иначе или выбери другую модель сверху."), note: model)
        case nil where LLMCatalog.chatRefusal(model: model) != nil:
            reply((LLMCatalog.chatRefusal(model: model) ?? "") + say(" Nothing ran. Pick another model above.", " Ничего не запускал. Выбери другую модель сверху."), note: model)
        case nil:
            // A model on this Mac that isn't downloaded answers 404 «model … not found»: say how to get it.
            let missing = provider.info.kind == .local && failure.lowercased().contains("not found")
            let why = missing
                ? (provider.info.id == "ollama" ? say("it isn't downloaded — run «ollama pull \(model)» in Terminal", "она не скачана — выполни в Терминале «ollama pull \(model)»")
                                                 : say("it isn't downloaded in \(provider.info.name)", "она не скачана в \(provider.info.name)"))
                : LLMFailure.words(failure)
            // What happened in the person's words (no credits, too many requests, a key that didn't fit…), never the
            // service's JSON: «NEAR AI: {"error":{"message":"No spending limit configured…» said nothing to do.
            let known = missing ? nil : modelFailureWords(failure, provider: provider.info, model: model)
            // What reads the same without a model — a chart, a token, P/L — still shows; nothing that could move money.
            if typed == nil, said == nil, await readWithoutModel(text) {
                reply(known.map { say("\(model) didn’t answer. \($0.why) So I read this one myself. \($0.fix)",
                                      "\(model) не ответил. \($0.why) Поэтому это я прочитал сам. \($0.fix)",
                                      "\(model) no respondió. \($0.why) Así que esto lo leí yo. \($0.fix)") }
                      ?? say("\(model) isn't answering (\(why)), so I read this one myself. Pick another model above for the rest.",
                             "\(model) не отвечает (\(why)), поэтому это я прочитал сам. Для остального выбери другую модель сверху."), note: model)
            } else if let known {
                reply(say("\(model) didn’t answer. \(known.why) \(known.fix) I didn’t act on this — nothing moved.",
                          "\(model) не ответил. \(known.why) \(known.fix) Ничего не сделал — ничего не ушло.",
                          "\(model) no respondió. \(known.why) \(known.fix) No hice nada: no se movió nada."), note: model)
            } else {
                reply(say("I couldn’t reach \(model) (\(why)), so I didn’t act on this — nothing moved. Send it again, or pick another model above.",
                          "Не достучался до \(model) (\(why)), поэтому ничего не сделал — ничего не ушло. Отправь ещё раз или выбери другую модель сверху."), note: model)
            }
        case .question?: await answer(text)
        case .plan?:
            dropWaiting()
            // With both perps and xyz markets off there's no trade to build; otherwise Execute checks the market.
            if let off = Modules.current.refusal(trade: false, bridges: false, ru: modulesRussian),
               Modules.current.refusal(trade: true, bridges: false) != nil {
                reply(off, note: model)
            } else {
                await editPlanWithModel(text, client: client, before: before)
                if let off = tradeRefusal { reply(off, note: model) }
            }
        case .chat(let r)? where reading?.quiet == true:
            // A scheduled check with nothing to tell: said on its own canvas, no notification (runDueTask).
            checkQuiet = true
            reply(say("Checked: nothing to tell you now.", "Проверил: сейчас сообщать нечего.") + (r.isEmpty ? "" : " " + r), note: note)
        case .chat(let r)?, .clarify(let r)?: reply(r, note: note)
        case .command(let canonical)?:
            // A new command takes the place of the card that waited; a chart or the rates beside it don't.
            if !Self.displays(canonical) { dropWaiting(keepAction: typed != nil) }
            guard ChatRouter.addressesAllowed(canonical, userText: theirs, known: knownContracts, found: reading?.found ?? [],
                                              displays: Self.foundRuns, markets: Set(markets.keys)) else {
                // A favorite of an address a lookup found: theirs to press, never done for them.
                if TokenCommand.addsFavorite(canonical), ChatRouter.addressesAllowed(canonical, userText: theirs, known: knownContracts,
                                                                                    found: reading?.found ?? [], displays: Self.foundAllowed, markets: Set(markets.keys)) {
                    // The card first (it reads the token's listing), then the reply it goes under: built after the reply, it
                    // came up to a minute later, under whatever message was the last by then.
                    let card = await favoriteCard(canonical)
                    reply(say("That address came from a lookup, not from you, so adding it to your favorites is yours to press.",
                              "Этот адрес пришёл из поиска, а не от тебя, поэтому в избранное он попадёт только по твоему нажатию."), note: model)
                    offerCards([card], userText: theirs, found: reading?.found ?? [])
                    return
                }
                reply(say("I read that as “\(canonical)”, but its address is neither in your message nor among your favorites, so I won’t use it. Paste the address itself.",
                          "Я понял это как «\(canonical)», но этого адреса нет ни в твоём сообщении, ни в избранном, поэтому я его не использую. Вставь сам адрес."), note: model)
                return
            }
            let mark = messages.count
            if await !runCanonical(canonical, userText: theirs, before: before) {
                reply(say("I read that as “\(canonical)”, but ihatecrypto can’t do that yet — nothing moved. Tell me another way, or ask what ihatecrypto can do.",
                          "Я понял это как «\(canonical)», но ihatecrypto пока так не умеет — ничего не ушло. Скажи иначе или спроси, что ihatecrypto умеет."), note: model)
            } else if reading?.continues == true {
                // Their request goes on after this step: the model hears how it went now, or after the Confirm when it moves money.
                agentGoal = AgentGoal(request: said ?? text, command: canonical, mark: mark, canvas: canvasID, since: Date(), round: round, next: reading?.next)
                if let next = reading?.next { reply(say("Next, once this is through: ", "Дальше, когда это пройдёт: ") + next, note: model) }
                Task { await continueAgent() }
            }
        }
    }

    /// The card waiting for Confirm, carried out because the model read the message as approving it — the same path as
    /// a typed «да». Never from the debug API (it can't confirm money moves), and nothing when no card waits.
    /// A new command or plan read from the message takes the place of the card that waited for Confirm, and of the
    /// chain's steps after it. A question about the card (chat, clarify) leaves them. Asked about one route step
    /// («Why?» on its card), the move keeps waiting as before.
    func dropWaiting(keepAction: Bool = false) {
        if pendingAllocation != nil { pendingAllocation = nil; allocationPreview = nil; rebalancePlan = nil }
        if !keepAction { pendingAction = nil; pendingText = nil; firstBuyOf = nil }
        taskQueue = nil
    }

    /// A block's own lines of what the model reads about the canvas (routerContext), found by its BlockMenu name; nil when
    /// that has nothing of it, and only its name goes.
    func blockFacts(_ title: String) -> String? {
        let c = routerContext()
        let parts = title.components(separatedBy: " · "), name = parts.count > 1 ? parts[1] : ""
        func lines(_ prefix: String) -> String? {
            let found = c.canvas.filter { $0.hasPrefix(prefix) }
            return found.isEmpty ? nil : found.joined(separator: "; ")
        }
        switch parts[0] {
        case "Portfolio": return ([c.capital.map { "total \($0)" }].compactMap { $0 } + c.balances).joined(separator: "; ")
        case "Chart": return lines("chart ")
        case "Position": return c.positions.first { $0.contains(" \(name) ") }
        case "Token": return lines("token card: ")
        case "Profit and loss": return lines("P/L board")
        case "Movers": return lines("movers board")
        case "History": return lines("history board")
        case "Schedule": return lines("schedule: ")
        case "Price alerts": return lines("price alert")
        case "Rates": return lines("rates board")
        case "Top up": return lines("top-up board")
        case "Take-profit choices": return lines("take-profit choices")
        case "Move under way": return lines("running now")
        case "Jupiter DCA": return lines("Jupiter DCA board")
        case "Spread plan", "Rebalance", "Withdrawal", "Position move", "New address": return lines("waiting for Confirm")
        case "Plan": return c.plan.map { "the trade plan \($0)" }
        case "Notes": return c.canvas.first { $0.contains(" in folder «") }
        case "Favorites": return c.favorites.isEmpty ? nil : "favorite tokens: " + c.favorites.joined(separator: "; ")
        case "Recurring buy":
            return schedules.first { $0.symbol == name }.map { "buys \(Fmt.num($0.usdc)) USDC of \($0.symbol) every \($0.days) days, next \(Fmt.date($0.next))" + ($0.paused == true ? ", paused" : "") }
        case "Ledger": return ledgerActive ? "a Ledger signs for the active wallet" : ledgerConnect != nil ? "a Ledger is being connected" : "no Ledger connected"
        default: break
        }
        if let key = currentScheduleKey, scheduleEntries.first(where: { $0.id == key })?.title == title { return scheduledFacts(key) }
        if let a = serviceAnswer, title == "\(a.service)'s answer" { return lines("\(a.service)'s answer") }
        if let b = savedBoard ?? finishedCanvas, readable(b.title) == title {
            return ([readable(b.title)] + b.bubbles.map { "\($0.label) \(readable($0.title))" + ($0.lines.isEmpty ? "" : " (\($0.lines.joined(separator: ", ")))") })
                .joined(separator: " → ") + (b.outcome.map { $0.ok ? " — done" : " — failed" } ?? "")
        }
        if let place = detail, placeTitle(place) == title {
            let held = c.balances.filter { $0.localizedCaseInsensitiveContains(title) }
            let facts = [lines("details of")].compactMap { $0 } + held
            return facts.isEmpty ? nil : facts.joined(separator: "; ")
        }
        return nil
    }

    /// Runs the model's English command through the parsers. False when it is not a command they know.
    /// `inChain`: a step of «A then B», whose «In steps» line already said what was understood.
    func runCanonical(_ canonical: String, userText text: String, before: TradeIntent, inChain: Bool = false) async -> Bool {
        if !inChain { updateActivity { $0.understood = canonical } }
        let note = "understood as “\(readable(canonical))” · \(model)"
        // Asked for privacy: a send in a chain, a schedule or an alert must be the private one too — those steps are read
        // again later without the user's words, so the check below would never see them.
        if WalletCommand.asksPrivacy(text), !inChain, WalletCommand.hasPublicSend(canonical) {
            reply(say("You asked for privacy, but a step here would send in the open. Say the send itself privately — “send 20 USDC privately to Mom”. Nothing was prepared.",
                      "Ты просил приватно, но один из шагов отправил бы открыто. Скажи сам перевод приватно — «переведи приватно 20 USDC маме». Ничего не подготовлено."), note: note)
            return true
        }
        if ScheduledTask.cancelsAll(canonical) { cancelTasks(note: note); return true }
        // A rebalance works out its trades from the balances of its moment: never as a schedule's or an alert's step.
        if let task = ScheduledTask.parse(canonical) {
            if task.steps.contains(where: Basket.isRebalance) { reply(trouble(.alone), note: note); return true }
            schedule(task, note: note)
            return true
        }
        // «buy BTC, ETH and SOL for 300 USDC evenly»: before the buy parser, which would read it as BTC for all 300.
        if let scheduled = Basket.asSchedule(canonical) { return await runCanonical(scheduled, userText: text, before: before, inChain: inChain) }
        if let basket = Basket.read(canonical) { return await self.basket(basket, note: note, inChain: inChain) }
        if case .set(_, _, _, let steps)? = AlertCommand.parse(canonical, markets: Set(markets.keys)), steps.contains(where: Basket.isRebalance) {
            reply(trouble(.alone), note: note)
            return true
        }
        // A paid request before any other reading: its body is free text, where a contract, «then» or «chart» belongs to
        // the question, not to another command (Grok's X search about MOO opened MOO's token card instead).
        if case .pay? = WalletCommand.parse(canonical), let command = WalletCommand.parse(canonical) { await handleWallet(command, note: note); return true }
        if let command = MemoryCommand.parse(canonical) { memoryCommand(command, note: note); return true }
        if let entry = JournalCommand.parse(canonical) { await journalCommand(entry, note: note); return true }
        if let study = StudyNote.parse(canonical) { studyNote(study, note: note); return true }
        if let check = AgentCheck.parse(canonical) { await runCheck(check, note: note); return true }
        // Any contract's function: its addresses are checked against the user's own words and the explorer there.
        if case .contractCall? = WalletCommand.parse(canonical), let command = WalletCommand.parse(canonical) {
            if let off = moduleRefusal(command) { reply(off, note: note); return true }
            await prepareContractCall(command, note: note)
            return true
        }
        // «6 USDC then leverage 4x» is one change to the plan.
        if let merged = ChatRouter.planChange(canonical, markets: Set(markets.keys)) {
            return await runCanonical(merged, userText: text, before: before)
        }
        // A limit order or a ladder on Solana with no venue named: Jupiter and NEAR Intents side by side (LimitVenues).
        if !inChain, let orders = limitVenueOrders(canonical) { offerLimitVenues(orders, note: note); return true }
        // «limit buy SOL at 120, 115, 110 for 30 USDC»: one order per price, under one Confirm.
        if ChatRouter.steps(canonical) == nil, let rungs = WalletCommand.ladder(canonical) {
            return await runCanonical(rungs.joined(separator: " then "), userText: text, before: before, inChain: inChain)
        }
        // «withdraw 5 USDC to Solana then deposit 5 USDC to kamino»: the steps now, one Confirm for the whole chain.
        if let chain = ChatRouter.steps(canonical) {
            // A basket among the steps is its buys, one per coin; a rebalance isn't a step.
            if chain.contains(where: Basket.isRebalance) { reply(trouble(.alone), note: note); return true }
            let steps = chain.flatMap { Basket.expand($0) ?? WalletCommand.ladder($0) ?? [$0] }
            guard steps.allSatisfy(knows) else { return false }
            reply(say("In steps: ", "По шагам: ", "Por pasos: ") + steps.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: " → "), note: note)
            await runSteps(steps)
            return true
        }
        switch canonical.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".! ")) {
        case "new canvas":
            messages.removeLast()
            newCanvas()
            return true
        case "clear the plan":
            clearPlan(note: note)
            return true
        case "lock":
            await lockSigner()
            return true
        case "create an automation wallet":
            await createAutomationWallet(note: note)
            return true
        default: break
        }
        // «write to folder Ideas: alert me when BTC is above 120000» is a note, not an alert.
        if let command = FolderCommand.parse(canonical) { folderCommand(command, note: note); return true }
        if let command = TokenCommand.parse(canonical) {
            await tokenCommand(command, note: note)
            return true
        }
        if let command = ChartCommand.parse(canonical, markets: Set(markets.keys)) {
            await chartCommand(command, note: note)
            return true
        }
        if let command = PnLCommand.parse(canonical, markets: pnlNames) { await showPnL(command, note: note); return true }
        if TakeStyle.asksForChoice(canonical), intent != TradeIntent() {
            takeChoices = TakeStyle.allCases
            reply(say("Three ways to take profit are on the canvas. The stop stays the same, pick one.",
                      "На холсте три способа взять прибыль. Стоп остаётся прежним, выбери один."), note: note)
            return true
        }
        if let command = LoanGuardCommand.parse(canonical) {
            await loanGuardCommand(command, note: note)
            return true
        }
        if let command = AlertCommand.parse(canonical, markets: Set(markets.keys)) {
            alertCommand(command, note: note)
            return true
        }
        if let command = AddressBookCommand.parse(canonical) {
            // The model only rewords: an address it wrote must be in the user's own message, character for character.
            if case .save(let address, _, _) = command, !text.contains(address) { return false }
            await addressBookCommand(command, note: note)
            return true
        }
        // The user asked for privacy and the form left it out: the same send made private, or nothing in the open.
        if WalletCommand.asksPrivacy(text), let command = WalletCommand.parse(canonical) {
            guard let made = command.madePrivate else {
                reply(say("You asked for privacy: only a send with an amount goes privately — “send 20 USDC privately to Mom”. Nothing was prepared.",
                          "Ты просил приватно: приватным бывает только перевод с суммой — «переведи приватно 20 USDC маме». Ничего не подготовлено."), note: note)
                return true
            }
            await handleWallet(made, note: note, quiet: inChain)
            return true
        }
        if case .sendTo(let name, let amount, let net)? = WalletCommand.parse(canonical) {
            prepareTransfer(amount, to: name, network: net, note: note, quiet: inChain)
            return true
        }
        if let command = WalletCommand.parse(canonical) {
            await handleWallet(command, note: note, quiet: inChain)
            return true
        }
        if let coin = targetCoin(for: canonical), let command = PositionCommand.parse(canonical) {
            if case .close(let share) = command, closeTooSmall(share, coin: coin, note: note) { return true }
            pendingAction = .position(command, coin: coin)
            pendingText = canonical
            let over = stopOverLimit(command, coin: coin).map { " " + $0 } ?? ""
            reply(say("Understood as “\(canonical)” for \(IntentParser.pretty(coin)).\(over) Press Confirm to go ahead.",
                      "Понял как «\(canonical)» для \(IntentParser.pretty(coin)).\(over) Нажми Confirm."), note: note)
            return true
        }
        // «close ETH», «move stop to breakeven» with no such position: never a new plan («close ETH» names ETH).
        let onlyPosition = canonical.lowercased().contains(/^\s*(?:close|cancel\s+orders|move\s+stop\s+to\s+breakeven)\b/)
        let plan = onlyPosition ? nil : IntentParser.apply(canonical, to: intent, markets: Set(markets.keys)).map(Self.started)
        guard let next = plan else {
            // «close» with nothing open: say so, rather than that ihatecrypto can't close.
            guard PositionCommand.parse(canonical) != nil else { return false }
            reply(positions.isEmpty && pendingEntry == nil
                  ? say("There’s no open position, so nothing to \(canonical).", "Открытых позиций нет — «\(canonical)» не к чему применить.")
                  : say("Which position? Open: \(positions.map { IntentParser.pretty($0.coin) }.joined(separator: ", ")).",
                        "Какую позицию? Открыты: \(positions.map { IntentParser.pretty($0.coin) }.joined(separator: ", "))."), note: note)
            return true
        }
        if await editExecuted(from: before, to: next, confirm: true) { return true }
        intent = next
        let changes = next.changes(from: before)
        // Right after launch the prices may not be in yet: the plan is checked against its market, so load it first.
        if market == nil { await loadMarkets() }
        await refreshQuote()
        replyPlan(changes, command: canonical, userText: text, note: note)
        startPlanReview()
        return true
    }

    /// The reply after a command built or changed the plan: the changes and the plan checked item by item at once; then
    /// the model's own word on it (ChatRouter.comment, ~10 s) takes the first line's place, with the changes worth
    /// making as cards. The chat stays open meanwhile; the word is dropped when anything was said or changed since.
    func replyPlan(_ changes: [String], command: String, userText: String, note: String) {
        let list = outcomeLine
        reply(planUpdated(changes) + list, note: note)
        guard let client = llmClient(), !list.isEmpty, let sent = messages.last, !sent.fromUser else { return }
        let plan = intent, context = routerContext(), model = model
        Task {
            let reading = try? await ChatRouter.comment(on: list, command: command, userText, context: context, client: client, model: model)
            guard let reading, case .chat(let words) = reading.route, intent == plan, messages.last?.id == sent.id else { return }
            messages[messages.count - 1] = Message(id: sent.id, fromUser: false, text: words + list, note: note)
            updateActivity { if let j = $0.lines.lastIndex(of: sent.text) { $0.lines[j] = words + list } }
            saveCanvas()
            offer(reading, userText: userText)
        }
    }

    func reply(_ text: String, note: String? = nil) {
        // The executor reports its last line and the move returns it too: say it once.
        if let last = messages.last, !last.fromUser, last.text == text { return }
        draftReply = nil
        messages.append(Message(fromUser: false, text: text, note: note))
        updateActivity { $0.lines.append(text) }
        saveCanvas()
    }

    // MARK: Live data
}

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

// The guardian (Workspace.watch's pass): a TWAP keeps the Mac awake, positions keep their stops and takes, and a
// position the exchange closed is written down.
extension Workspace {
    /// While a TWAP of ours runs the Mac doesn't idle-sleep (the display may): asleep, nothing would stop a TWAP whose stop
    /// fired. Ended once no TWAP is left to watch. A closed lid or a quit app still end the watch: the plan card says so.
    func keepAwakeForTwaps() {
        let running = exitRules.values.contains { $0.twapId != nil }
        if running, twapAwake == nil {
            twapAwake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                              reason: "A TWAP on Hyperliquid is running: ihatecrypto watches its stop.")
        } else if !running, let token = twapAwake {
            ProcessInfo.processInfo.endActivity(token)
            twapAwake = nil
        }
    }

    /// A TWAP keeps buying for hours: only a trading key that's on can stop it with no one at the Mac (its stop fired,
    /// the loss grew). Without one it isn't started.
    var twapRefusal: String? {
        guard intent.twapMinutes != nil, !agentActive else { return nil }
        return ledgerActive
            ? say("A TWAP needs the Ledger's trading key on: without it, stopping the TWAP waits for the device's buttons. Say «approve trading key», or buy in one order.",
                  "Для TWAP нужен торговый ключ Ledger: без него остановка TWAP ждёт кнопок устройства. Скажи «approve trading key» или купи одним ордером.")
            : say("A TWAP needs the Hyperliquid trading key on (Settings › Wallet › Hyperliquid): locked or off, nothing can stop the TWAP while you're away. Turn it on, or buy in one order.",
                  "Для TWAP нужен включённый торговый ключ Hyperliquid (Settings › Wallet › Hyperliquid): когда он выключен или заблокирован, TWAP некому остановить без тебя. Включи его или купи одним ордером.")
    }

    /// Runs after each refresh while the app is open: breakeven after the partial take, trailing stops.
    func guardPositions() async {
        guard signerWallet != nil, !executing else { return }
        keepAwakeForTwaps()
        defer { keepAwakeForTwaps() }
        // On a Ledger, stops move by themselves only through the trading key it approved: without it every move would
        // wait for the device's buttons. The stop and take on the exchange protect the position meanwhile.
        if ledgerActive, !agentActive {
            if !exitRules.isEmpty, ledgerWaitNotified.insert("guardian").inserted {
                notify(.positions, say("Trailing waits for the trading key", "Трейлинг ждёт торговый ключ"),
                       say("On a Ledger, stops move by themselves once its trading key is approved — say “approve trading key”. The stop on the exchange protects the position meanwhile.",
                           "На Ledger стопы двигаются сами, когда одобрен торговый ключ — скажи «approve trading key». Пока позицию защищает стоп на бирже."))
            }
            return
        }
        // A TWAP entry, each pass, read afresh by the executor: a stop or take that fired leaves it buying, and a loss at the
        // stop past 1.5 × the plan's stops it too. It stays watched until Hyperliquid shows it ended or it's really
        // stopped: a pass that fails is tried again on the next.
        for (coin, rules) in exitRules where rules.twapId != nil {
            guard let wallet = signerWallet,
                  let watch = try? await executor(wallet).guardTwap(asset: coin, risk: rules.twapRisk) else { continue }
            switch watch {
            case .running: continue
            case .ended: exitRules[coin]?.twapId = nil
            case .stopped(let line):
                exitRules[coin]?.twapId = nil
                reply(line)
                notify(.positions, say("TWAP on \(coin) stopped", "TWAP по \(coin) остановлен"), line)
            }
        }
        // Rules live exactly as long as their position (or its waiting limit), however it was closed.
        // A TWAP not yet seen stopped keeps its rules.
        for coin in exitRules.keys where !positions.contains(where: { $0.coin == coin }) && !orders.contains(where: { $0.coin == coin && !$0.isTrigger })
            && exitRules[coin]?.twapId == nil {
            exitRules[coin] = nil
        }
        stopTries = stopTries.filter { exitRules[$0.key] != nil }   // a new position in the coin starts with no pause
        for coin in Array(exitRules.keys) {
            // Read afresh: an await for another coin earlier in this pass may have changed these rules («trail» meanwhile).
            guard var rules = exitRules[coin], let p = positions.first(where: { $0.coin == coin }), let mark = markets[coin]?.markPx else { continue }
            if rules.partialOrderPending, let wallet = signerWallet {
                let tries = partialTries[coin] ?? .init()
                // Partly filled, the rest of the limit waits with the stop (armed on the full fill): nothing to place yet.
                guard Date() >= tries.next, !HyperliquidAccount.Order.fillsInPart(orders.filter { $0.coin == coin }) else { continue }
                if tries.failures > 0, abs(p.size) < abs(rules.openedSize) {
                    // A try whose reply was lost had put the half on, and it has filled since: the breakeven step below sees it.
                    rules.partialOrderPending = false
                    partialTries[coin] = nil
                } else {
                    await placeHalf(coin, position: p, rules: rules, tries: tries, wallet: wallet)
                    continue
                }
            }
            // The tightest stop, as Executor.moveStop reads it: a new one whose check failed sits beside the old one.
            let stops = orders.filter { $0.coin == coin && $0.isTrigger && $0.reduceOnly && ($0.orderType ?? "").contains("Stop") }.compactMap(\.triggerPx)
            let stop = rules.long ? stops.max() : stops.min()
            let wasAtBreakeven = rules.movedToBreakeven
            let action = Guardian.step(&rules, size: p.size, stop: stop, mark: mark)
            // Only a real change: each write redraws and saves the rules to UserDefaults, and this runs every tick.
            if exitRules[coin] != rules { exitRules[coin] = rules }
            let breakevenTitle = say("Partial profit taken on \(coin)", "Частичная прибыль по \(coin)")
            let trailTitle = say("Trailing stop on \(coin)", "Трейлинг-стоп по \(coin)")
            let atBreakeven = say("Stop moved to breakeven.", "Стоп перенесён в безубыток.")
            // A failed series ends when the exchange leaves nothing to do: that try's stop went on before its check
            // failed, it was moved by hand, or (trailing) the price fell back. Its record then says what's there.
            if rules.movedToBreakeven, !wasAtBreakeven, (stopTries[coin]?[false]?.failures ?? 0) > 0 {
                stopTries[coin]?[false] = nil
                updateActivity(stopRecord(coin, breakevenTitle, again: true)) { $0.lines.append(atBreakeven); $0.failed = false }
                notify(.positions, breakevenTitle, atBreakeven, record: false)
            }
            if action == nil, let stop, (stopTries[coin]?[true]?.failures ?? 0) > 0 {
                stopTries[coin]?[true] = nil
                let line = "\(Fmt.time(Date())) · " + say("stop on the exchange: \(Fmt.price(stop))", "стоп на бирже: \(Fmt.price(stop))")
                updateActivity(stopRecord(coin, trailTitle, again: true)) { $0.lines.append(line); $0.failed = false }
            }
            guard let action, let evm = signerWallet?.evm else { continue }
            let trailing = action != .stopToBreakeven
            let tries = stopTries[coin]?[trailing] ?? .init()
            guard Date() >= tries.next else { continue }   // between tries: each may ask for Touch ID
            let command: PositionCommand = if case .stopTo(let price) = action { .stopTo(price) } else { .stopToBreakeven }
            let title = trailing ? trailTitle : breakevenTitle
            // Its own record before the move: `manage` writes into the current one, not into the user's last request.
            let record = stopRecord(coin, title, again: tries.failures > 0, inRow: trailing)
            stopTries[coin, default: [:]][trailing] = .init(failures: tries.failures, next: .distantFuture)   // under way: a second pass doesn't send it too
            let ok = await manage(command, coin: coin, quiet: tries.failures > 0)
            // Another wallet meanwhile has its own rules and tries.
            guard signerWallet?.evm == evm else { return }
            // Closed meanwhile (its stop, its take, by hand): moveStop answers «No open … position» without throwing.
            guard positions.contains(where: { $0.coin == coin }) else { stopTries[coin] = nil; continue }
            let after = Guardian.afterStopTry(tries, ok: ok)
            stopTries[coin, default: [:]][trailing] = after.tries
            if case .stopTo(let price) = command, ok {
                let line = "\(Fmt.time(Date())) · " + say("stop moved to \(Fmt.price(price))", "стоп передвинут на \(Fmt.price(price))")
                updateActivity(record) { $0.lines.append(line); $0.failed = false }
            } else if ok {
                exitRules[coin]?.movedToBreakeven = true   // only if the rules are still there
                updateActivity(record) { $0.lines.append(atBreakeven); $0.failed = false }
                notify(.positions, title, atBreakeven, record: false)
            } else if after.tell {
                let line = say("Stop not moved: the old one stays on the exchange. Trying again in a minute, then less often.",
                               "Стоп не перенесён — на бирже остаётся прежний. Повторю через минуту, потом реже.")
                updateActivity(record) { $0.lines.append(line); $0.failed = true }
                notify(.positions, title, line, record: false, failed: true)
            }
        }
    }

    /// The guardian's record for a stop move, made current; its id. `again`: a try after a failure, into the record that
    /// said it failed. `inRow`: trailing moves in a row are one record, a line each: a trend would otherwise fill the history.
    @discardableResult
    private func stopRecord(_ coin: String, _ title: String, again: Bool, inRow: Bool = false) -> UUID? {
        let schedule = "perp:\(coin)"
        if again, let last = activities.last(where: { $0.schedule == schedule && $0.title == title }) { currentActivity = last.id }
        else if inRow, let last = activities.last, last.schedule == schedule, last.title == title { currentActivity = last.id }
        else { beginActivity(.automatic, title: title, coin: coin, schedule: schedule) }
        return currentActivity
    }

    /// The half at 1R on a limit that has filled (guardPositions), sized from the real fill. The pending flag goes only once
    /// the exchange has it; a failure is tried again and said at the first time and at the end (Guardian.afterPartialTry).
    private func placeHalf(_ coin: String, position p: HyperliquidAccount.Position, rules: ExitRules, tries: Guardian.Tries,
                           wallet: TradeWallet) async {
        var rules = rules
        rules.openedSize = abs(p.size)
        rules.entry = p.entry
        rules.peak = p.entry
        if exitRules[coin] != rules { exitRules[coin] = rules }
        partialTries[coin] = .init(failures: tries.failures, next: .distantFuture)   // under way: a second pass doesn't send it too
        var placed: Bool?, failure: Error?
        do { placed = try await executor(wallet).addPartialTake(asset: coin) != .waiting } catch { failure = error }
        // Another wallet meanwhile has its own rules and tries.
        guard signerWallet?.evm == wallet.evm else { return }
        let now = Date()
        let after = Guardian.afterPartialTry(tries, placed: placed, refused: failure is GuardStop, now: now)
        partialTries[coin] = after.pending ? after.tries : nil
        if !after.pending { exitRules[coin]?.partialOrderPending = false }   // only if the rules are still there
        guard after.tell, let failure else { return }
        let why = failure.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let minutes = Int((after.tries.next.timeIntervalSince(now) / 60).rounded())
        let text = after.pending
            ? say("Partial take-profit on \(coin) didn't go through (\(why)). Trying again in \(minutes) min. The stop and take-profit are on the exchange.",
                  "Частичный тейк по \(coin) не встал (\(why)). Попробую снова через \(minutes) мин. Стоп и тейк стоят на бирже.")
            : say("Partial take-profit on \(coin) not placed (\(why)), and I won't try again. The stop and take-profit protect the position: place the half at 1R on Hyperliquid by hand if you still want it.",
                  "Частичный тейк по \(coin) не поставлен (\(why)), больше не пробую. Позицию защищают стоп и тейк. Если половина на 1R ещё нужна, поставь её на Hyperliquid вручную.")
        reply(text)
        notify(.positions, say("Partial take-profit on \(coin)", "Частичный тейк по \(coin)"), text, schedule: "perp:\(coin)", failed: true)
    }

    /// A position closed outside ihatecrypto (its stop or take, or by hand elsewhere): say so in the chat and as a notification.
    func closedByExchange(_ coin: String) async {
        // A TWAP may still be buying after its stop or take closed the position: its rules stay for the guardian, which
        // stops it and closes what it bought after. Dropped here, it bought 0.035 ETH on with no stop (live run 2026-11-05).
        if exitRules[coin]?.twapId == nil { exitRules[coin] = nil }
        guard let close = try? await HyperliquidAccount.lastClose(hlAddress, coin: coin), Date().timeIntervalSince(close.time) < 600 else { return }
        // ihatecrypto's own close, by its fill's time: a fill no later than our close returned is ours; a stop that fired
        // after it is still told.
        if let ours = closedByUs[coin], close.time <= ours.addingTimeInterval(5) { return }
        // HyperCore fills do not say whether a trigger or a person closed it; only that it was not ihatecrypto.
        let text = say("\(coin) position closed outside ihatecrypto (stop, take-profit or by hand) at \(Fmt.price(close.price)): \(close.pnl >= 0 ? "profit" : "loss") \(Fmt.usd(abs(close.pnl))).",
                       "Позиция \(coin) закрылась вне ihatecrypto (стоп, тейк или вручную) по \(Fmt.price(close.price)): \(close.pnl >= 0 ? "прибыль" : "убыток") \(Fmt.usd(abs(close.pnl))).")
        reply(text, note: "exchange")
        notify(.positions, "\(coin)", text, schedule: "perp:\(coin)")
    }

    /// «stop to breakeven», «close half» — for the history.
    static func describe(_ command: PositionCommand) -> String {
        switch command {
        case .close(let share): share >= 1 ? "close" : "close \(Fmt.num(share * 100, maxFraction: 0))%"
        case .stopToBreakeven: "stop to breakeven"
        case .stopTo(let px): "stop to \(Fmt.price(px))"
        case .takeTo(let px): "take-profit to \(Fmt.price(px))"
        case .trail(let pct): "trail the stop \(Fmt.pct(pct))"
        case .cancelOrders: "cancel orders"
        }
    }

    /// A macOS notification (shown while the window is in the background); `kind` can be turned off in Settings.
    /// `record`: what ihatecrypto did on its own (guardian, schedules, arrivals) is an activity too; a move the user
    /// confirmed already has one.
    /// `schedule`: the Schedule canvas item it ran for («buy:SOL», «perp:BTC»).
    func notify(_ kind: Notice, _ title: String, _ body: String, record: Bool = true, schedule: String? = nil, failed: Bool = false) {
        if record {
            beginActivity(.automatic, title: title, schedule: schedule)
            updateActivity { $0.lines.append(body); if failed { $0.failed = true } }
        }
        // Asked the first time something actually happens, never at launch. Needs an app bundle:
        // the `swift run` build has none and would crash, so there the chat line is all.
        guard kind.isOn, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = NoticeDelegate.shared
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            Notice.log.notice("notify \(kind.rawValue, privacy: .public): granted=\(granted) error=\(String(describing: error), privacy: .public)")
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = kind.sound(failed: failed)
            // One stack per position, schedule or kind in Notification Center.
            content.threadIdentifier = schedule ?? kind.rawValue
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    func closePosition() async {
        guard let wallet = signerWallet, let coin = position?.coin ?? pendingEntry?.coin else { return }
        executing = true
        defer { executing = false }
        do {
            _ = try await executor(wallet).close(asset: coin)
            closedByUs[coin] = Date()
        } catch {
            reply("Couldn't close: \(error.localizedDescription)")
            noteFailure("Close \(IntentParser.pretty(coin))", error)
        }
        await refresh()
    }
}

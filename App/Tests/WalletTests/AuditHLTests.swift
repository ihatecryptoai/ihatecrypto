import ExecutionCore
import Foundation
import HyperliquidSigning
import IhatecryptoCore
@testable import TradeExecution
import Testing

// The 2026-11-18 money-loss audit, on Hyperliquid: a limit held to the card's bound, and a reply that didn't come read
// from what is on the exchange rather than said as «nothing happened».

private func d(_ s: String) -> Decimal { Decimal(string: s)! }

/// A plan as `prepare` hands it to `execute`, its card drawn at `mark` (FakeHL's mark is 3000).
private func plan(_ phrase: String, mark: Decimal = 3000) throws -> Executor.Prepared {
    let market = Market(name: "ETH", markPx: mark, szDecimals: 4, maxLeverage: 25, index: 0)
    let intent = try #require(IntentParser.apply(phrase, to: TradeIntent(), markets: ["ETH"]))
    let sizing = try #require(Plan.evaluate(intent, market: market).sizing)
    return Executor.Prepared(intent: intent, market: market, sizing: sizing, leverage: 2, bridge: nil, changes: [], steps: [], preparedAt: Date())
}

/// `act` on an executor against FakeHL as `setup` leaves it: what it returned, or the error's words, and FakeHL after.
private func run<T>(_ setup: (inout FakeHL.State) -> Void, _ act: (Executor) async throws -> T) async -> (value: T?, text: String, state: FakeHL.State) {
    URLProtocol.registerClass(FakeHL.self)
    defer { URLProtocol.unregisterClass(FakeHL.self) }
    FakeHL.lock.withLock {
        FakeHL.state = .init()
        setup(&FakeHL.state)
    }
    let journal = Journal(url: FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jsonl"))
    let executor = Executor(wallet: TradeWallet(solana: "", evm: "0x0"), signer: ZeroSigner(), journal: journal) { line in
        FakeHL.lock.withLock { FakeHL.state.reported.append(line) }
    }
    var value: T?, text = ""
    do { value = try await act(executor) } catch { text = error.localizedDescription }
    return (value, text, FakeHL.lock.withLock { FakeHL.state })
}

private let market = "long ETH risk $0.5 stop 3% take 6% leverage 2x"

extension FakeHyperliquid {
    @Suite struct AuditHLTests {
        /// The card says «no worse than» its own mark with 1%. The mark may be up to 1% away at Confirm: the IOC's limit
        /// stays at the card's bound, where from the fresh mark it reached about 2% from the card's.
        @Test func aMarketEntrysLimitNeverPassesTheCardsBound() async throws {
            let shown = HLAction.price(2975 * d("1.01"), szDecimals: 4)   // what the card printed
            #expect(Executor.entryLimit(card: 2975, now: 3000, long: true, szDecimals: 4) == shown && shown < 3030)
            // The mark moved the trade's way: the fresh, tighter limit.
            #expect(Executor.entryLimit(card: 2975, now: 2950, long: true, szDecimals: 4) == d("2979.5"))
            #expect(Executor.entryLimit(card: 3000, now: 3000, long: true, szDecimals: 4) == 3030)
            // A short's limit is a floor: the higher of the two.
            #expect(Executor.entryLimit(card: 3025, now: 3000, long: false, szDecimals: 4) == HLAction.price(3025 * d("0.99"), szDecimals: 4))
            #expect(Executor.entryLimit(card: 3025, now: 3050, long: false, szDecimals: 4) == d("3019.5"))

            // Through execute: the card at 2975, the exchange at 3000. Filled, it gets its stop as before.
            let p = try plan(market, mark: 2975)
            var r = await run({ s in s.entry = { s in s.position = p.sizing.size; return filled("\(p.sizing.size)", at: "3001") } }) { try await $0.execute(p) }
            #expect(r.state.entryLimit == "\(shown)" && r.state.sent == ["leverage", "entry", "sl+tp"] && r.value?.entry == 3001, "\(r.text)")
            // What the tighter limit misses didn't fill: said as nothing opened, with nothing after it.
            r = await run({ s in s.entry = { _ in noMatch } }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "entry"])
            #expect(r.text.hasPrefix("The entry didn't fill") && r.text.contains("No position"))
        }

        /// An entry whose reply was lost is read back more than once: /info may show the fill a moment late. Found, it
        /// gets its stop. Not found after several reads, the chat doesn't claim nothing is open for good.
        @Test func aLostEntryReplyIsReadBackSeveralTimes() async throws {
            let p = try plan(market)
            // Two reads come back empty (/info lagging), the third shows the fill: the stop goes on. The finding itself:
            // the first empty read was taken for «nothing is open».
            var r = await run({ s in s.entry = { s in s.position = p.sizing.size; s.stale = (2, 0); return nil } }) { try await $0.execute(p) }
            #expect(r.value?.size == p.sizing.size && r.state.sent == ["leverage", "entry", "sl+tp"] && r.state.stale.reads == 0, "\(r.text)")
            #expect(r.state.reported.contains { $0.hasPrefix("The entry's reply didn't come, but the ETH position is open") })
            // The first two reads fail, the third shows the position: the same.
            r = await run({ s in s.entry = { s in s.position = p.sizing.size; s.down = 2; return nil } }) { try await $0.execute(p) }
            #expect(r.value?.size == p.sizing.size && r.state.sent == ["leverage", "entry", "sl+tp"], "\(r.text)")
            // A position on the other side (opened elsewhere while the money travelled) isn't this order's fill: it gets
            // no stop from this plan, and the chat says what is there.
            r = await run({ s in s.position = d("-0.01") }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "entry"])
            #expect(r.text.contains("is a short of 0.01, not the long this order opens") && r.text.contains("no stop was placed"))
            // Nothing shows: the money should be free, and a late fill would have no stop.
            r = await run({ _ in }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "entry"])
            #expect(r.text.contains("no ETH position is open after several reads") && r.text.contains("WITHOUT a stop") && r.text.contains("«close ETH»"))
            // The positions never read: it doesn't say either.
            r = await run({ s in s.positionsDown = true }) { try await $0.execute(p) }
            #expect(r.value == nil && r.text.contains("can't be read") && !r.text.contains("no ETH position is open"))
        }

        /// A limit whose stop was turned down is cancelled. A cancel that gets no answer leaves it on the book: said with
        /// the way to remove it, not as a bare network error. Never seen on the book isn't «not there» either.
        @Test func aLimitLeftWithoutItsStopIsSaidWhenItsCancelIsLost() async throws {
            let p = try plan("long ETH limit 2990 risk $0.5 stop 3% take 6% leverage 2x")
            let book: [String: Any] = ["coin": "ETH", "oid": 9, "isTrigger": false, "limitPx": "2990", "orderType": "Limit", "reduceOnly": false, "side": "B",
                                       "sz": "\(p.sizing.size)"]
            let mixed = #"{"status":"ok","response":{"type":"order","data":{"statuses":[{"resting":{"oid":9}},{"error":"Trigger order has invalid price."}]}}}"#
            // A cancel can go twice: it goes once more, then the chat says where things stand.
            var r = await run({ s in s.cancelLost = true; s.entry = { s in s.orders = [book]; return mixed } }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "limit sl+tp", "cancel 9", "cancel 9"] && r.state.orders.count == 1)
            #expect(r.text.hasPrefix("Limit rejected: Trigger order has invalid price"))
            #expect(r.text.contains("may still wait on the book without its stop: its cancel got no answer") && r.text.contains("«cancel the limit»")
                && r.text.contains("WITHOUT a stop"))
            // Filled in part just before the cancel that was lost: a position, not «it waits on the book». It gets its
            // stop for what is open, and the chat says the rest may still be on the book.
            let part = d("0.002")
            #expect(part < p.sizing.size)
            r = await run({ s in s.cancelLost = true; s.entry = { s in s.orders = [book]; s.position = part; return mixed } }) { try await $0.execute(p) }
            #expect(r.value?.size == part && r.state.sent == ["leverage", "limit sl+tp", "cancel 9", "cancel 9", "sl+tp"], "\(r.text)")
            #expect(r.state.protections.first?["s"] as? String == "0.002")
            #expect(r.state.reported.contains { $0.hasPrefix("The rest of the ETH limit may still wait on the book: its cancel got no answer") && $0.contains("«cancel the limit»") })
            // Filled whole just before the cancel, and /info shows the fill two reads late: still a position that gets
            // its stop, whether the cancel answered or its reply was lost. One read after the cancel said «no position».
            for lost in [false, true] {
                r = await run({ s in
                    s.cancelLost = lost
                    s.entry = { s in s.orders = [book]; s.position = p.sizing.size; s.stale = (2, 0); return mixed }
                }) { try await $0.execute(p) }
                #expect(r.value?.size == p.sizing.size && r.state.stale.reads == 0, "\(lost) \(r.text)")
                #expect(r.state.sent == ["leverage", "limit sl+tp"] + Array(repeating: "cancel 9", count: lost ? 2 : 1) + ["sl+tp"], "\(lost) \(r.state.sent)")
            }
            // Filled in part before the book ever listed the entry: nothing was cancelled, so the rest may still rest
            // there, and the chat says so beside the stop for what is open.
            r = await run({ s in s.entry = { s in s.position = part; return mixed } }) { try await $0.execute(p) }
            #expect(r.value?.size == part && r.state.sent == ["leverage", "limit sl+tp", "sl+tp"], "\(r.text)")
            #expect(r.state.reported.contains { $0.hasPrefix("The rest of the ETH limit may still wait on the book: the book didn't list it to cancel") })
            // Cancelled, and nothing filled after several reads: said as cancelled, with no «rest» left to speak of.
            r = await run({ s in s.entry = { s in s.orders = [book]; return mixed } }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "limit sl+tp", "cancel 9"] && r.text.hasSuffix("was cancelled. No position."))
            // The book never lists it in these reads: no position, and what to do if it shows up later.
            r = await run({ s in s.entry = { _ in mixed } }) { try await $0.execute(p) }
            #expect(r.value == nil && r.state.sent == ["leverage", "limit sl+tp"])
            #expect(r.text.contains("No position") && r.text.contains("«cancel the limit»"))
        }

        /// «close half» whose reply was lost: what is open now says how much closed. Said as a failure, the same words
        /// again closed half of what was left.
        @Test func aPartialCloseWhoseReplyIsLostIsReadFromThePosition() async throws {
            let half = PositionCommand.close(d("0.5"))
            let open: (inout FakeHL.State) -> Void = { s in s.position = d("0.01"); s.orders = [stop(2, "2940"), take(3, "3120")] }
            var r = await run({ s in open(&s); s.close = { s in s.position = d("0.005"); return nil } }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.state.sent == ["close sell"])
            #expect(r.value?.hasPrefix("Closed 0.005 ETH (the reply didn't come") == true && r.value?.contains("0.005 left") == true, "\(r.text)")
            // Two reads still show the whole position (/info lagging), the third shows the close.
            r = await run({ s in open(&s); s.close = { s in s.position = d("0.005"); s.stale = (2, d("0.01")); return nil } }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.value?.hasPrefix("Closed 0.005 ETH (the reply didn't come") == true && r.state.stale.reads == 0, "\(r.text)")
            // Still whole after several reads: unknown, and not to be repeated blind. The size is the one read now.
            r = await run({ s in open(&s) }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.value == nil && r.text.contains("the ETH position reads 0.01 now") && r.text.contains("before closing more"))
            r = await run({ s in open(&s); s.close = { s in s.position = d("0.012"); return nil } }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.value == nil && r.text.contains("the ETH position reads 0.012 now"))
            // The positions don't read: it doesn't claim either way.
            r = await run({ s in open(&s); s.close = { s in s.positionsDown = true; return nil } }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.value == nil && r.text.contains("can't be read") && r.text.contains("before closing more"))
            // A reply that came is read as before.
            r = await run({ s in open(&s); s.close = { s in s.position = d("0.005"); return filled("0.005") } }) { try await $0.manage(half, asset: "ETH") }
            #expect(r.value == "Closed 0.005 ETH at 2,999. 0.005 left, stop and take-profit in place.", "\(r.value ?? r.text)")
        }

        /// «stop to breakeven» while a TWAP still buys: the stop is breakeven only for what is held, and the line says so
        /// instead of «the trade can no longer end in a loss». Without a TWAP the line is as it was.
        @Test func breakevenWhileATwapStillBuysPromisesNoMoreThanItHolds() async throws {
            let held: (inout FakeHL.State) -> Void = { s in s.position = d("0.01"); s.entryPx = "2900"; s.orders = [stop(2, "2800")] }
            let twap: [String: Any] = ["state": ["coin": "ETH", "side": "B", "sz": "0.1", "minutes": 120], "status": ["status": "activated"], "twapId": 77]
            var r = await run({ s in held(&s); s.twaps = [twap] }) { try await $0.manage(.stopToBreakeven, asset: "ETH") }
            let line = try #require(r.value, "\(r.text)")
            #expect(r.state.sent == ["sl", "cancel 2"])
            #expect(line.hasPrefix("Stop at breakeven for the 0.01 ETH held so far: 2,905.5") && line.contains("The TWAP is still buying") && line.contains("«cancel the TWAP»"))
            #expect(!line.contains("can no longer end in a loss"))
            r = await run(held) { try await $0.manage(.stopToBreakeven, asset: "ETH") }
            #expect(r.value?.hasPrefix("Stop at breakeven: 2,905.5") == true && r.value?.contains("can no longer end in a loss") == true, "\(r.text)")
        }
    }
}

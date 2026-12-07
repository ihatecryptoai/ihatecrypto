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

// Live data: balances, positions, prices and markets read and refreshed for the window (Workspace.swift keeps them).
extension Workspace {
    func refresh() async {
        // No NEAR address here while the signer has one: a status read at launch or after a move that named none left it
        // out, and the wallet's NEAR was missing from the balance until a NEAR Intents move asked the signer again (≈ 241
        // NEAR for days, 2026-11-17 and 2026-12-02). The status takes no Touch ID, and loadSigner then derives nothing.
        if nearAddress == nil, !LedgerAccount.active, activeWallet?.kind ?? "phrase" == "phrase", SignerClient.isAvailable,
           let s = try? await SignerClient().send(.status), s.hasWallet == true, s.nearAddress != nil {
            await loadSigner()
        }
        // The wallet this read is for. Switched meanwhile, the new one gets its own read: this one's equity point and
        // «money arrived» (the old wallet's balances against the new one's) are dropped, not written into it.
        let wallet = (activeWalletID, solanaAddress, hlAddress)
        func same() -> Bool { wallet == (activeWalletID, solanaAddress, hlAddress) }

        refreshesStarted += 1
        let read = RefreshReads(generation: refreshesStarted)
        // The first read of a wallet waits for every network, as before: the balance shows only once it's whole. After
        // that each network gets `Self.readLimit`: one that hangs no longer holds every other number for minutes. It lands
        // when it answers, unless a newer refresh landed first (land).
        let limit: Duration = updatedAt == nil ? .seconds(600) : Self.readLimit
        _ = await Self.$landings.withValue(read) { () async -> Bool in
            async let m = reading("markets", limit) { await self.loadMarkets() }
            async let s = reading("solana", limit) { await self.loadSolana() }
            async let h = reading("hyperliquid", limit) { await self.loadHL() }
            async let b = reading("base", limit) { await self.loadBase() }
            async let r = reading("robinhood", limit) { await self.loadRobinhood() }
            async let t = reading("tokens", limit) { await self.refreshTokens() }
            async let a = reading("automation", limit) { await self.loadAutomationBudget() }
            async let c = reading("bitcoin", limit) { await self.loadBitcoin() }
            return await [m, s, h, b, r, t, a, c].allSatisfy { $0 }
        }
        // Every network's numbers in one update of the window, with the time they were read. A refresh that started
        // before the last one that landed is older than what's on screen: its numbers go (a loan already repaid came back
        // in /state and the model's context that way, 2026-10-28).
        read.landed = true
        guard read.generation > newestLanded else { return }
        newestLanded = read.generation
        // Money that came is what this refresh's numbers add to the ones on screen as it lands: two refreshes that overlap
        // each tell only their own change, never the same money twice (P/L subtracted it twice).
        let before = (solana?.usdc, solana?.sol, base?.usdc), wasRead = updatedAt != nil
        read.assigns.forEach { $0() }
        if wasRead, same() { announceIncoming(before: before) }
        // A network past its limit keeps its last numbers (the first read of a wallet waits for all of them).
        if same() { updatedAt = Date(); recordEquity(); rememberBalance() }
        // Not waited for: a spammed address takes many pages, and the balances above shouldn't sit behind it.
        if !holdingsLoading { Task { await loadHoldings() } }
        if delegatesReadFor != hlAddress.lowercased(), !foreignDelegates.isEmpty { foreignDelegates = [:] }   // the last wallet's
        if AddressCheck.isEVM(hlAddress), delegatesReadFor != hlAddress.lowercased() || delegatesUnread { Task { await readDelegations() } }
        if let w = previewWallet {
            Task {
                let open = await executor(w).resolveTransit()
                if open != inTransit { inTransit = open }
            }
        }
        await refreshQuote()
    }

    /// The wallet's EVM address on every network ihatecrypto knows: delegated by EIP-7702 to someone else's contract there
    /// (research E-7), money a move brings to it can be taken, so that move's card says so (variant B: Confirm stays).
    /// Read once per wallet a launch: the signer has no network to read it with.
    func readDelegations() async {
        let me = hlAddress.lowercased()
        delegatesReadFor = me
        delegatesUnread = false
        var found: [String: String] = [:], unread = false
        await withTaskGroup(of: (String, String??).self) { group in
            for net in EVMNetwork.all {
                group.addTask { (net.key, ((try? await net.rpc.call("eth_getCode", [me, "latest"])) as? String).map(Batch7702.foreignDelegate)) }
            }
            for await (key, delegate) in group {
                if let delegate { if let d = delegate { found[key] = d } } else { unread = true }
            }
        }
        guard hlAddress.lowercased() == me else { return }
        if found != foreignDelegates { foreignDelegates = found }
        if unread { delegatesUnread = true }   // a node that didn't answer is asked again at the next refresh
    }

    /// While refresh() reads the networks at once, what each one read waits and lands with the rest: the reads end a few
    /// hundred milliseconds apart, and each assignment was its own redraw of the rail, the portfolio and its cards.
    /// `landed`: a Task started inside the refresh keeps the task-local after it; what it reads then assigns at once.
    final class RefreshReads {
        var assigns: [() -> Void] = [], landed = false
        /// Which refresh this is, counted from launch: a later one's numbers are never replaced by an earlier one's.
        let generation: Int
        init(generation: Int) { self.generation = generation }
    }

    /// How long refresh() waits for one network's read before it shows the rest.
    nonisolated static let readLimit: Duration = .seconds(20)

    /// Runs `read` and returns when it ends (true) or after `limit` (false), whichever is first. A read past its limit
    /// isn't cancelled (a cancelled request would show up as that network's error): it goes on and lands late, through land().
    @discardableResult
    static func limited(_ limit: Duration = readLimit, _ read: @escaping () async -> Void) async -> Bool {
        let (ended, end) = AsyncStream<Bool>.makeStream()
        Task { await read(); end.yield(true) }
        let timer = Task { try? await Task.sleep(for: limit); end.yield(false) }
        var done = false
        for await finished in ended { done = finished; break }
        end.finish()
        timer.cancel()
        return done
    }

    /// One network's read within `limit`, numbered: a read past its limit still lands, unless a later read of the same
    /// network landed first (a refresh after a move reads again, and the read before the move can't land over it).
    func reading(_ network: String, _ limit: Duration, _ read: @escaping () async -> Void) async -> Bool {
        let number = networkReads.begin(network)
        #if DEBUG_API
        // `defaults write app.ihatecrypto.mac.dev hangNetwork bitcoin`: that network's reads answer a minute late, for a live
        // check that the others land without it (POST /refresh).
        let late = UserDefaults.standard.string(forKey: "hangNetwork") == network
        #else
        let late = false
        #endif
        return await Self.$networkRead.withValue((network, number)) {
            await Self.limited(limit) {
                if late { try? await Task.sleep(for: .seconds(60)) }
                await read()
            }
        }
    }

    /// Assigns now, or with the rest of the refresh it's part of. Its checks (still the same wallet?) go inside: they're
    /// made when it lands. A read that comes in after its refresh landed (past its time limit) assigns only while no
    /// newer refresh has landed: otherwise it's older than what's on screen, and goes.
    /// The number of the read of `network` beginning now: refresh()'s own (Workspace.reading), or the next one for a loader
    /// called on its own (after a move), taken when it starts so reads are ordered by when they began.
    func beginRead(_ network: String) -> Int {
        Self.networkRead.flatMap { $0.network == network ? $0.number : nil } ?? networkReads.begin(network)
    }

    /// Read `number` of `network` lands only if no read of it that began later landed first, and counts as landed only
    /// when `applies` (still the same wallet): a stale read of the last wallet never blocks the new one's.
    func land(_ network: String, _ number: Int, applies: @escaping () -> Bool = { true }, _ assign: @escaping () -> Void) {
        let gated: () -> Void = { [self] in
            guard applies(), networkReads.may(network, number) else {
                #if DEBUG_API
                if applies() { droppedReads.append("\(network) #\(number)") }
                #endif
                return
            }
            networkReads.landed(network, number)
            assign()
        }
        guard let read = Self.landings else { gated(); return }
        if !read.landed { read.assigns.append(gated) } else { gated() }
    }

    /// Every token on the other networks, read at once and assigned together (each assignment after an await is a
    /// redraw). What the app counts elsewhere is skipped: USDC, Aave's aUSDC and the Morpho vault on Base, USDC on
    /// Arbitrum, USDG on Robinhood Chain, and ETH on Base and Robinhood (gas, counted with gasETH).
    func loadHoldings() async {
        holdingsLoading = true
        defer { holdingsLoading = false }
        let me = hlAddress, nearAccount = nearAddress, evm = AddressCheck.isEVM(hlAddress)
        // Aave's aUSDC and Morpho's vault shares off Base are read as lending positions, not as tokens.
        async let lending: Void = loadLending()
        async let protocols: Void = loadProtocols()
        async let base = evm ? await Holdings.evm("base", address: me, native: false, skip: [EVMRPC.baseUSDC, AaveV3.baseAUSDC, MorphoVault.gauntletUSDCPrime]) : []
        async let arbitrum = evm ? await Holdings.evm("arbitrum", address: me, native: true,
                                                      skip: [EVMRPC.arbitrumUSDC, AaveV3.arbitrum.aUSDC, MorphoVault.arbitrum.address]) : []
        async let ethereum = evm ? await Holdings.evm("ethereum", address: me, native: true, skip: [AaveV3.ethereum.aUSDC, MorphoVault.ethereum.address]) : []
        async let polygon = evm ? await Holdings.evm("polygon", address: me, native: true, skip: [AaveV3.polygon.aUSDC]) : []
        async let robinhood = evm ? await Holdings.evm("robinhood", address: me, native: false, skip: [EVMRPC.robinhoodUSDG]) : []
        async let tempo = evm ? await Holdings.evm("tempo", address: me, native: false, skip: []) : []
        async let hyperevm = evm ? await Holdings.evm("hyperevm", address: me, native: false, skip: []) : []
        async let optimism = evm ? await Holdings.evm("optimism", address: me, native: true, skip: []) : []
        // BNB Chain has no explorer to list its tokens: the ones bought here are asked for by contract.
        let boughtOnBNB = costBasis.keys.compactMap { $0.hasPrefix("bnb:") ? String($0.dropFirst(4)) : nil }
        async let bnb = evm ? await Holdings.evm("bnb", address: me, native: true, skip: [], extra: boughtOnBNB) : []
        async let spot = evm ? await Holdings.hyperliquidSpot(user: me) : []
        async let near = nearAccount != nil ? await Holdings.near(account: nearAccount ?? "") : []
        // A network that didn't answer keeps its tokens from the last read instead of dropping out of the total.
        let read: [(chain: String, tokens: [Holding]?)] = [("base", await base), ("arbitrum", await arbitrum), ("ethereum", await ethereum),
                                                           ("polygon", await polygon), ("robinhood", await robinhood), ("tempo", await tempo), ("hyperevm", await hyperevm), ("optimism", await optimism), ("bnb", await bnb), ("hyperliquid", await spot),
                                                           ("near", await near)]
        _ = await (lending, protocols)
        var found = read.flatMap { r in r.tokens ?? otherTokens.filter { $0.chain == r.chain } }
        // A vault's shares a contract call just brought, before the explorer lists them.
        if evm { found += await missingDeposits(found, owner: me) }
        // Another wallet since: its read starts now. refresh() starts none while this one runs, and the new wallet's
        // tokens waited for the next round, 30 s.
        guard me == hlAddress, nearAccount == nearAddress else { Task { if !holdingsLoading { await loadHoldings() } }; return }
        if found != otherTokens { otherTokens = found }
        if !holdingsLoaded { holdingsLoaded = true }
        rememberBalance()
        // Every network's gas coin is known now: dollars without it get their way out offered (once a network).
        offerGasWays()
    }

    /// Base balances at our EVM address and Aave's rate; quiet on errors (the rest of the portfolio still shows).
    func loadBase() async {
        guard AddressCheck.isEVM(hlAddress) else { return }
        let rpc = EVMRPC.base, me = hlAddress, number = beginRead("base")
        async let usdc = rpc.tokenBalance(EVMRPC.baseUSDC, owner: me)
        async let supplied = rpc.tokenBalance(AaveV3.baseAUSDC, owner: me)
        async let vault = MorphoVault.value(me, MorphoVault.base)
        async let eth = rpc.balance(me)
        async let arb = EVMRPC.arbitrum.tokenBalance(EVMRPC.arbitrumUSDC, owner: me)
        // The rates move slowly: re-read them every ten minutes, not on every refresh.
        let stale = aaveCheckedAt.map { Date().timeIntervalSince($0) > 600 } ?? true
        async let rates: (aave: Decimal?, morpho: Decimal?) = stale ? (try? await AaveV3.verify(AaveV3.base), await MorphoRates.netAPY(MorphoVault.base)) : (nil, nil)
        // Awaited first, assigned together: every assignment after an await is one more redraw of the window.
        let u = try? await usdc, a = try? await supplied, m = try? await vault, e = try? await eth, arbitrum = try? await arb, r = await rates
        land("base", number, applies: { [self] in me == hlAddress }) { [self] in
            guard me == hlAddress else { return }   // another wallet since: its own read follows
            if let u, let a, let e {
                let b = (usdc: Decimal(u) / 1_000_000, aave: Decimal(a) / 1_000_000, morpho: Decimal(m ?? 0) / 1_000_000,
                         eth: Decimal(e) / Decimal(sign: .plus, exponent: 18, significand: 1))
                // A tuple isn't Equatable: without this check @Observable redraws on every refresh.
                if base.map({ $0 != b }) ?? true { base = b }
            }
            if let arbitrum { arbitrumUSDC = Decimal(arbitrum) / 1_000_000 }
            if let apy = r.aave {
                aaveAPY = apy
                morphoAPY = r.morpho
                aaveCheckedAt = Date()
            }
        }
    }

    func loadMarkets() async {
        let number = beginRead("markets")
        do {
            let read = try await Hyperliquid.markets()
            land("markets", number) { [self] in
                markets = read
                marketsError = nil
                let names = Dictionary(uniqueKeysWithValues: Market.Group.allCases.map { g in (g, markets(g, limit: g == .crypto ? 25 : 30).map(\.name)) })
                if names != marketNames { marketNames = names }
            }
        } catch {
            land("markets", number) { [self] in marketsError = error.localizedDescription }
        }
    }

    /// The wallet's bitcoin at all its addresses, from a public Esplora server, and its own sends still waiting. A failed
    /// read keeps the last one.
    func loadBitcoin() async {
        guard let address = bitcoinAddress else {
            if bitcoinSats != .none { bitcoinSats = .none }
            if !bitcoinWaiting.isEmpty { bitcoinWaiting = [] }
            return
        }
        let number = beginRead("bitcoin")
        await scanBitcoinGap()
        let places = bitcoinPlaces, own = Set(places.map(\.address))
        // All addresses at once (a handful); one that doesn't answer keeps the last total.
        let read = await withTaskGroup(of: Esplora.Balance?.self) { group in
            for p in places { group.addTask { try? await Esplora.balance(p.address, own: own) } }
            var all: [Esplora.Balance?] = []
            for await b in group { all.append(b) }
            return all
        }
        guard !read.contains(where: { $0 == nil }) else { return }
        var total = Esplora.Balance.none, seen: [String: Esplora.Waiting] = [:]
        for case let b? in read {
            total.confirmed += b.confirmed
            total.pending += b.pending
            total.spendable += b.spendable
            for w in b.waiting where w.ours && w.out > 0 { seen[w.id] = w }
        }
        let waiting = seen.values.sorted { $0.rate < $1.rate }
        let rate = waiting.isEmpty ? nil : try? await Esplora.feeRate()
        land("bitcoin", number, applies: { [self] in address == bitcoinAddress }) { [self] in
            guard address == bitcoinAddress else { return }
            if total != bitcoinSats { bitcoinSats = total }
            if waiting != bitcoinWaiting { bitcoinWaiting = waiting }
            if rate != bitcoinFeeRate { bitcoinFeeRate = rate }
        }
    }

    func loadSolana() async {
        guard AddressCheck.isSolana(solanaAddress) else {
            solana = nil
            solanaError = solanaAddress.isEmpty ? nil : "Check the Solana address format."
            return
        }
        // All at once, assigned together: every assignment after an await is one more redraw of the window.
        let owner = solanaAddress, nearAccount = nearAddress, number = beginRead("solana")
        async let balance = Solana.balance(owner: owner)
        async let lendPositions = try? JupiterLend.positions(user: owner)
        async let kaminoPositions = try? Kamino.positions(wallet: owner)
        // ok false: Kamino didn't answer, and the last read stays (a nil loan is no position there).
        async let backpack = { () async -> (ok: Bool, loan: Kamino.Loan?) in
            do { return (true, try await Kamino.loan(wallet: owner, market: Kamino.backpackMarket)) } catch { return (false, nil) }
        }()
        async let nearBalance = { () async -> (near: Decimal, wrapped: Decimal)? in
            guard let nearAccount else { return nil }
            return try? await Near.balance(account: nearAccount)
        }()
        // Another wallet since the read began: its results aren't this one's, and its own read follows.
        func current() -> Bool { owner == solanaAddress && nearAccount == nearAddress }
        do {
            let s = try await balance
            // nil: Jupiter didn't answer (429), and the last read stays.
            let deposits = (await lendPositions).map { $0.filter { $0.assets > 0 }.map(LendDeposit.init) }
            let k = await kaminoPositions, n = await nearBalance
            var b = await backpack
            // Kamino's API can say «no position» seconds after one was made or while it stands (its servers lag behind
            // each other; the executor had already seen it): with a stock just gone from the wallet, or a position here
            // a moment ago, it's read again before the stock is shown nowhere. A real closure still lands, seconds later.
            let left = WalletCommand.kaminoStocks.contains { st in
                (heldOnSolana(st) ?? 0) > (s.tokens.first { $0.contract == WalletCommand.kaminoStockMints[st] }?.amount ?? 0)
            }
            if b.ok, b.loan == nil, kaminoLoan != nil || left {
                for _ in 0..<3 {
                    try? await Task.sleep(for: .seconds(2))
                    if let again = try? await Kamino.loan(wallet: owner, market: Kamino.backpackMarket) { b = (true, again); break }
                }
            }
            // The main market's position, for a loan on it: only with something deposited there (nothing, nothing owed).
            // ok false: unread, and the last read stays.
            var main: (ok: Bool, loan: Kamino.Loan?) = (k != nil, nil)
            if let k, !k.isEmpty {
                do { main = (true, try await Kamino.loan(wallet: owner, market: Kamino.mainMarket)) } catch { main = (false, nil) }
            }
            land("solana", number, applies: current) { [self] in
                guard current() else { return }
                solana = s.pricing(from: solana?.tokens ?? [])
                solanaError = nil
                if let deposits, deposits != lendDeposits { lendDeposits = deposits }
                if let k {
                    kamino = k.reduce(0) { $0 + $1.valueUSD }
                    let byCoin = k.map { KaminoDeposit(coin: $0.symbol, usd: $0.valueUSD, apy: $0.apy) }
                    if byCoin != kaminoDeposits { kaminoDeposits = byCoin }
                }
                // None is no position: Kamino closes it when everything comes out (its rent comes back with it).
                if b.ok, b.loan != kaminoLoan { kaminoLoan = b.loan }
                if b.ok, !kaminoLoanRead { kaminoLoanRead = true }
                if main.ok, main.loan != kaminoMainLoan { kaminoMainLoan = main.loan }
                if let n { (near, nearWrapped) = (n.near + n.wrapped, n.wrapped) }
            }
            // What the deposits earned: not with every balance read (Jupiter's free API answers 429 to many).
            if let deposits, !deposits.isEmpty, Date().timeIntervalSince(lendEarnedAt ?? .distantPast) > 300 {
                lendEarnedAt = Date()
                Task { [self] in
                    // A refused read (429) asks again in a minute rather than five.
                    guard let e = try? await JupiterLend.earnings(user: owner, positions: deposits.map(\.address)) else {
                        lendEarnedAt = Date().addingTimeInterval(-240)
                        return
                    }
                    // Only the Solana address: the NEAR one is still being derived right after launch.
                    if owner == solanaAddress, e != lendEarned { lendEarned = e }
                }
            }
        } catch {
            // A failed read keeps the last balances: set to nil, the rail and the canvas's cards went blank until the next one.
            if current() { solanaError = error.localizedDescription }
        }
    }

    func loadHL() async {
        guard AddressCheck.isEVM(hlAddress) else {
            hl = nil
            hlError = hlAddress.isEmpty ? nil : "Check the address format: 0x and 40 hex characters."
            return
        }
        // All at once, assigned together: every assignment after an await is one more redraw of the window.
        let user = hlAddress
        hlReadsStarted += 1
        let readNumber = hlReadsStarted, readAt = Date()
        async let balance = Hyperliquid.balance(user: user)
        async let openPositions = try? HyperliquidAccount.positions(user)
        async let openOrders = try? HyperliquidAccount.openOrders(user)
        async let vault = try? HyperliquidAccount.vaultEquity(user: user, vault: HLGuard.hlpVault)
        async let dexes = { () async -> [String: (accountValue: Decimal, withdrawable: Decimal)] in
            var out: [String: (accountValue: Decimal, withdrawable: Decimal)] = [:]
            for dex in Hyperliquid.hip3Dexes { out[dex] = try? await Hyperliquid.dexBalance(user: user, dex: dex) }
            return out
        }()
        do {
            let b = try await balance
            // A request that failed keeps what was read before: read as «none», the position left the canvas and
            // looked closed by its stop («closed by the exchange» notice) until the next refresh brought it back.
            let p = (await openPositions)?.filter { $0.size != 0 } ?? positions
            let o = (await openOrders) ?? orders, v = await vault, d = await dexes
            // Another wallet since the read began: its positions would read as this one's closed («closed by the
            // exchange», exit rules cleared). Dropped; the new wallet's own read follows. Dropped too when a newer
            // refresh landed while this one hung: its positions and balance are older than the ones on screen.
            guard user == hlAddress, readNumber > hlNewestWritten else { return }
            hlNewestWritten = readNumber
            // The week's closes are read again when the open positions changed: after the positions and their
            // notices, so a stop-out never waits on the fills request (one more redraw, only then).
            let readFills = recentlyClosed == nil || Set(positions.map(\.coin)) != Set(p.map(\.coin))
            let before = Set(positions.map(\.coin))
            let waitingEntries = Set(orders.filter { !$0.isTrigger }.map(\.coin))
            hl = b
            hlError = nil
            positions = p
            offerTradingKey()
            // Tuples aren't Equatable: without these checks @Observable redraws on every refresh.
            if d.count != dexBalances.count || d.contains(where: { dex, new in dexBalances[dex].map { $0 != new } ?? true }) { dexBalances = d }
            orders = o
            if let v, hlp != (v.equity, v.lockedUntil) { hlp = (v.equity, v.lockedUntil) }
            // A position that vanished while we were not closing it was closed by its stop or take.
            // A move of ours ended after this read began: what vanished is checked at the next read. A close of ours is
            // known by its coin (closedByUs); a stop that fired meanwhile is still told.
            let gone = before.subtracting(positions.map(\.coin))
            if executing || lastOwnMove >= readAt {
                vanishedDuringMove.formUnion(gone)
            } else {
                let checked = gone.union(vanishedDuringMove.subtracting(positions.map(\.coin)))
                vanishedDuringMove = []
                for coin in checked where user == hlAddress { await closedByExchange(coin) }
                // A limit entry that became a position while nobody watched: it filled.
                for p in positions where !before.contains(p.coin) && waitingEntries.contains(p.coin) {
                    notify(.orders, say("Limit filled: \(IntentParser.pretty(p.coin))", "Лимитка исполнилась: \(IntentParser.pretty(p.coin))"),
                           say("\(p.size > 0 ? "Long" : "Short") \(Fmt.num(abs(p.size), maxFraction: 6)) at \(Fmt.price(p.entry)), its stop and take are on the exchange.",
                               "\(p.size > 0 ? "Лонг" : "Шорт") \(Fmt.num(abs(p.size), maxFraction: 6)) по \(Fmt.price(p.entry)), стоп и тейк стоят на бирже."),
                           schedule: "perp:\(p.coin)")
                }
            }
            // The HLP deposit's 4-day lock ended: say so once per lock.
            if let until = hlp.lockedUntil, until <= Date(), hlp.equity > 0,
               UserDefaults.standard.double(forKey: "hlpUnlockNoticed") != until.timeIntervalSince1970 {
                UserDefaults.standard.set(until.timeIntervalSince1970, forKey: "hlpUnlockNoticed")
                notify(.hlp, say("HLP unlocked", "HLP разблокирован"),
                       say("\(Fmt.usd(hlp.equity)) in the HLP vault can be withdrawn now.", "\(Fmt.usd(hlp.equity)) в хранилище HLP теперь можно вывести."))
            }
            if readFills, let fills = try? await TradeHistory.fills(user: user), user == hlAddress {
                let week = Date().addingTimeInterval(-7 * 86400)
                recentlyClosed = TradeHistory.stories(fills).filter { ($0.closed ?? .distantPast) > week }
            }
        } catch {
            // As on Solana: the last balance stays through a failed read.
            if user == hlAddress, readNumber > hlNewestWritten { hlError = error.localizedDescription }
        }
    }

    /// Re-quotes only when the amount to bridge changed, or whether the Hyperliquid account exists yet.
    func refreshQuote() async {
        if atr[intent.asset] == nil, let v = try? await Hyperliquid.atrPct(coin: intent.asset) { atr[intent.asset] = v }
        // The resolved plan's: «5 USDC» that sizes the trade is its margin, and the bridge brings what that needs.
        let amount: Bridge.Amount? = if let a = resolved.intent.amountUSDC { .send(a) }
            else if let need = Plan.bridgeNeed(resolved.intent, evaluation, hlWithdrawable: hl.map { $0.withdrawable + (market?.dex.flatMap { dexBalances[$0]?.withdrawable } ?? 0) }, mark: market?.markPx) {
                .arrive(Executor.bridgeArrive(need: need, margin: evaluation.sizing?.margin ?? 0, solanaUSDC: solana?.usdc))
            }
            else { nil }
        // A new Hyperliquid account pays a one-time opening fee on its first deposit; the plan shows it up front.
        let newAccount = if amount != nil, let evm = previewWallet?.evm { (try? await Hyperliquid.isNewAccount(evm)) ?? false } else { false }
        // Solana's USDC is in the key: when it's short, the money comes straight from an EVM network that has it.
        let key = amount.map { "\($0) \(newAccount) \(solana?.usdc ?? 0) \(openVia1Click == true)" }
        guard key != quotedKey else { return }
        quotedKey = key
        quote = nil
        quoteError = nil
        guard let amount else { fundingNet = nil; return }
        do {
            var q = try await Bridge.dryQuote(amount, newAccount: newAccount, oneClickFirst: newAccount && openVia1Click == true)
            // The executor picks the same way, from the same quote.
            let net = q.amountIn > (solana?.usdc ?? 0) ? EVMNetwork.funding(q.amountIn) { usdc(on: $0) } : nil
            if let net { q = try await Bridge.dryQuote(.send(q.amountIn), newAccount: newAccount, from: (net.relayChain, net.usdc, net.usdcDecimals)) }
            if quotedKey == key { quote = q; fundingNet = net }
        } catch {
            if quotedKey == key { quoteError = error.localizedDescription; quotedKey = nil; fundingNet = nil }
        }
    }

    /// A new Hyperliquid account opens with this trade: the user picks the bridge on two cards, with what each costs and
    /// how long it takes. Relay lands in seconds and carries Hyperliquid's one-time opening fee (≈ $1.20, 2026-09-28);
    /// NEAR Intents charges none but takes 2–4 min, and the entry then waits for the price to hold.
    func askOpeningRoute(_ q: BridgeQuote) {
        let fee = q.amountIn - q.reserve - q.amountOut, other = q.alternativeFee ?? 0
        let (relay, near) = q.provider == "Relay" ? (fee, other) : (other, fee)
        reply(say("Your Hyperliquid account opens with this trade. How should the USDC come from Solana?",
                  "Аккаунт Hyperliquid откроется этой сделкой. Как довезти USDC с Solana?"))
        offerCards([
            ChatRouter.Option(title: say("Open via Relay", "Открыть через Relay"),
                              comment: say("seconds · ≈ \(Fmt.usd(relay)), incl. Hyperliquid's one-time opening fee",
                                           "секунды · ≈ \(Fmt.usd(relay)), включая разовую плату Hyperliquid за открытие"),
                              command: Self.openVia + "relay"),
            ChatRouter.Option(title: say("Open via NEAR Intents", "Открыть через NEAR Intents"),
                              comment: say("2–4 min · ≈ \(Fmt.usd(near)), no opening fee, the entry waits for the price to hold",
                                           "2–4 мин · ≈ \(Fmt.usd(near)), без платы за открытие, вход — если цена устоит"),
                              command: Self.openVia + "oneclick"),
        ])
    }

    /// The card picked: the quote follows the choice and the trade is prepared with it.
    func chooseOpening(_ command: String) async {
        openVia1Click = command.hasSuffix("oneclick")
        quotedKey = nil
        await refreshQuote()
        await prepareExecution()
    }

    /// The plan again from now: balances, prices and a new bridge quote, then a fresh preparation. For a canvas that has
    /// gone stale or a preparation that failed on old numbers.
    func rerunPlan() async {
        quotedKey = nil
        await prepareExecution(rerun: true)
    }

    func loadSigner() async {
        let rulesAt = rulesSaves
        guard SignerClient.isAvailable, let status = try? await SignerClient().send(.status) else { return }
        AppLock.shared.update(codeSet: status.codeSet == true)
        if tasksTampered {
            tasksTampered = false
            reply(say("The scheduled tasks were changed outside ihatecrypto, so every one is paused. Check them in the Schedule and switch on only the ones you made.",
                      "Задачи по расписанию изменили вне ihatecrypto, поэтому все они на паузе. Проверь их в Schedule и включи только свои."))
        }
        if schedulesTampered {
            schedulesTampered = false
            reply(say("Your recurring buys were changed outside ihatecrypto, so every one is paused. Check each one's coin and amount in the Schedule and switch on only the ones you made.",
                      "Регулярные покупки изменили вне ihatecrypto, поэтому все они на паузе. Проверь монету и сумму каждой в Schedule и включи только свои."))
        }
        if alertsTampered {
            alertsTampered = false
            reply(say("Your price alerts were changed outside ihatecrypto, so every one is paused. Check each one's price and steps in the Schedule and switch on only the ones you made.",
                      "Алерты на цену изменили вне ihatecrypto, поэтому все они на паузе. Проверь цену и шаги каждого в Schedule и включи только свои."))
        }
        if exitRulesTampered {
            exitRulesTampered = false
            reply(say("The exit rules of your open positions (breakeven, trailing) were changed outside ihatecrypto, so they are off. The stops on the exchange stay where they are. Set the rules again if you want them.",
                      "Правила выхода по открытым позициям (безубыток, трейлинг) изменили вне ihatecrypto, поэтому они выключены. Стопы на бирже остались на месте. Задай правила заново, если они нужны."))
        }
        // The switch first, before anything can wait: the old wallet's card, rules and positions go at once.
        // A connected Ledger is one more wallet in the list; while it is the active one, its addresses are «ours» and
        // every move is signed on it (Ledger.swift). The signer's own choice stays as it was underneath.
        let ledger = LedgerAccount.saved
        let onLedger = ledger != nil && LedgerAccount.active
        signerHasWallet = status.hasWallet == true || ledger != nil
        wallets = (status.wallets ?? []) + (ledger.map { [$0.wallet] } ?? [])
        let active = onLedger ? LedgerAccount.id : status.activeWallet
        if active != activeWalletID { walletChanged(to: active) }
        // The addresses with the switch, before anything waits: a balance read started meanwhile would read the old
        // wallet's addresses into the new one.
        if let ledger, onLedger {
            let solana = ledger.solana ?? "", evm = ledger.evm ?? ""
            signerWallet = TradeWallet(solana: solana, evm: evm)
            if solanaAddress != solana { solanaAddress = solana }
            if hlAddress.lowercased() != evm.lowercased() { hlAddress = evm }
        } else if status.hasWallet == true, status.solanaAddress != nil || status.evmAddress != nil {
            // A key wallet leaves the other chain's address empty: its balances show nothing, its commands say why.
            let solana = status.solanaAddress ?? "", evm = status.evmAddress ?? ""
            signerWallet = TradeWallet(solana: solana, evm: evm)
            // The key holder defines the wallet: balances and plans follow it.
            if solanaAddress != solana { solanaAddress = solana }
            if hlAddress.lowercased() != evm.lowercased() { hlAddress = evm }
        } else {
            signerWallet = nil
        }
        // A phrase wallet imported before NEAR: the signer derives the address once (one unlock), then keeps it.
        // A key wallet has no NEAR account at all. The rest is assigned together after it: every assignment after an
        // await is one more redraw of the window.
        let phrase = activeWallet?.kind ?? "phrase" == "phrase"
        let near = onLedger ? nil : status.hasWallet == true && status.nearAddress == nil && phrase ? try? await SignerClient().send(.nearAddress).nearAddress : status.nearAddress
        let nearChanged = nearAddress != near
        nearAddress = near
        // Kept by the signer from the wallet's creation (or its first Bitcoin command): no unlock at launch for it.
        // A Ledger's from its own Bitcoin app's account, once read; the signer's phrase wallet isn't the one in use then.
        let ledgerKey = onLedger ? try? LedgerAccount.saved?.bitcoin?.key : nil
        let bitcoin = onLedger ? ledgerKey.flatMap { try? $0.receive(0..<1).first } : status.bitcoinAddress
        let bitcoinChanged = bitcoinAddress != bitcoin
        bitcoinAddress = bitcoin
        let xpub = onLedger ? ledgerKey?.hex : status.bitcoinXpub
        if bitcoinXpub != xpub { bitcoinXpub = xpub }
        // On a Ledger, the trading key it approved for its own Hyperliquid account; otherwise the signer wallet's.
        var agent: SignerReply?
        if onLedger, let evm = ledger?.evm { agent = try? await SignerClient().send(.ledgerAgent(owner: evm, create: false)) }
        agentAddress = onLedger ? agent?.agentAddress : status.agentAddress
        agentActive = onLedger ? agent?.agentActive ?? false : status.agentActive ?? false
        sessionLength = status.sessionLength ?? SignerSession.standard
        if rulesAt == rulesSaves { limits = status.limits ?? .standard }
        // The signer's trading rules are the ones in force: the app's own copy only follows them. A save that went in
        // after this status was read has the newer ones already.
        if rulesAt == rulesSaves, let t = limits.trading {
            var p = policy
            p.take(t)
            if p != policy { policy = p }
        } else if rulesAt == rulesSaves, status.limits != nil, policy.maxLeverage > Decimal(limits.leverageCap) {
            // Rules saved before the signer kept them (a style's 10×): the trading key's cap is what holds, so the screen
            // and the plans say it until the person saves theirs.
            policy.maxLeverage = Decimal(limits.leverageCap)
        }
        confirmedAddresses = (try? await SignerClient().send(.addressBook))?.addresses ?? confirmedAddresses
        // NEAR's balance is read with Solana's.
        if nearChanged { await loadSolana() }
        if bitcoinChanged { await loadBitcoin() }
    }
}

import Foundation
import HyperliquidSigning
import IhatecryptoCore
import OneClickKit
@testable import SolanaChain
import Testing
@testable import TradeExecution
import TxGuard
import WalletCore

// The guard's side of the 2026-11-15 review (its third pass). Public test addresses only.

private let me = "2EUrWmf5xMmWER9BtDbXbGbZjoL7R3eTDMXYR6H6cKPj"
private let policy = SolanaPolicy(owner: me, recipients: [])

/// A legacy message from readable parts, as GuardTests makes them.
private func message(_ keys: [String], _ ixs: [(program: Int, accounts: [Int], data: [UInt8])]) throws -> (SolanaMessage, [String]) {
    var m = Data([1, 0, 0]) + SolanaTransaction.compact(keys.count)
    for key in keys { m += try Base58.decode(key) }
    m += Data(count: 32) + SolanaTransaction.compact(ixs.count)
    for ix in ixs {
        m += Data([UInt8(ix.program)]) + SolanaTransaction.compact(ix.accounts.count) + Data(ix.accounts.map(UInt8.init))
        m += SolanaTransaction.compact(ix.data.count) + Data(ix.data)
    }
    return (try SolanaMessage.parse(message: m), keys)
}

private func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
/// deposit_token(amount, id): Anchor's 8 bytes, the amount, the order's 32.
private let relayDeposit: [UInt8] = [0x0b, 0x9c, 0x60, 0xda, 0x27, 0xa3, 0xb4, 0x13] + le(UInt64(2_000_000)) + Array(repeating: 1, count: 32)

/// One suite, so `swift test --filter Pass3GuardTests` runs them all.
@Suite struct Pass3GuardTests {
    // MARK: The priority fee a price with no limit pays

    /// With no limit of its own a transaction is given 3,000 units for each step of a built-in program and 200,000 for each
    /// of any other, 1.4 million at most: the priority fee is its price times that.
    @Test func theNetworksOwnLimitIsCountedByTheSteps() {
        let token = SPL.tokenProgram, budget = SolanaGuard.computeBudget, system = SolanaGuard.system
        #expect(SolanaGuard.defaultUnits(programs: []) == 0)
        #expect(SolanaGuard.defaultUnits(programs: [budget, system]) == 6_000)
        #expect(SolanaGuard.defaultUnits(programs: [budget, SPL.associatedTokenProgram, token]) == 403_000)
        #expect(SolanaGuard.defaultUnits(programs: [budget] + Array(repeating: token, count: 6)) == 1_203_000)
        #expect(SolanaGuard.defaultUnits(programs: [budget] + Array(repeating: token, count: 7)) == 1_400_000)
        // A program the guard can't name counts as any other: more units, never fewer.
        #expect(SolanaGuard.defaultUnits(programs: ["", "Vote111111111111111111111111111111111111111"]) == 400_000)
    }

    @Test func aPriceWithNoLimitIsHeldToWhatItsStepsPay() throws {
        let relay = SolanaGuard.relayDepository, keys = [me, relay, SolanaGuard.computeBudget]
        func fee(_ steps: Int, price: UInt64, limit: UInt32? = nil) throws -> Bool {
            let budget = [(2, [Int](), [3] + le(price))] + (limit.map { [(2, [Int](), [2] + le($0))] } ?? [])
            let (m, accounts) = try message(keys, budget + Array(repeating: (1, [1, 0, 0], relayDeposit), count: steps))
            let problems = SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).problems
            #expect(problems.allSatisfy { $0.contains("Priority fee") }, "\(problems)")
            return problems.isEmpty
        }
        // 20 lamports a unit. One deposit: 203,000 units, 0.00406 SOL, under the 0.005 SOL cap.
        #expect(try fee(1, price: 20_000_000))
        // Two: 403,000 units, 0.00806 SOL. Counted as a flat 200,000 it read 0.004 SOL and passed.
        #expect(try !fee(2, price: 20_000_000))
        // A limit it names is the one it pays for, 1.4 million at most.
        #expect(try fee(2, price: 20_000_000, limit: 100_000))
        #expect(try fee(1, price: 3_000_000, limit: 4_000_000_000))
        #expect(try !fee(1, price: 4_000_000, limit: 4_000_000_000))
        // A plain transfer is two built-in steps: 6,000 units, not 200,000.
        let transfer = try message([me, SolanaGuard.system, SolanaGuard.computeBudget], [(2, [], [3] + le(UInt64(30_000_000))), (1, [0, 0], [2, 0, 0, 0] + le(UInt64(1)))])
        #expect(SolanaGuard.check(transfer.0, accounts: transfer.1, policy: policy, tokenOwners: [:]).ok)
    }

    /// The fee the browser shows takes the same number: the guard's count for the transaction's steps, handed in.
    @Test func theFeeShownUsesTheLimitHandedIn() {
        let price = Data([3] + le(UInt64(1_000_000)))   // one lamport a unit
        #expect(SiteCheck.solanaFee(signatures: 1, budget: [price], unset: 403_000) == 408_000)
        #expect(SiteCheck.solanaFee(signatures: 1, budget: [price], unset: 6_000) == 11_000)
        #expect(SiteCheck.solanaFee(signatures: 1, budget: [price], unset: 9_000_000) == 1_405_000)
        // A limit the transaction names itself comes first.
        #expect(SiteCheck.solanaFee(signatures: 1, budget: [price, Data([2] + le(UInt32(50_000)))], unset: 403_000) == 55_000)
        #expect(SiteCheck.solanaFee(signatures: 1, budget: [], unset: 403_000) == 5_000)
    }

    // MARK: Relay's deposit on Solana

    @Test func aRelayDepositOnSolanaIsExactlyItsFortyEightBytes() throws {
        let keys = [me, SolanaGuard.relayDepository]
        let exact = try message(keys, [(1, [1, 0, 0], relayDeposit)])
        #expect(relayDeposit.count == 48)
        #expect(SolanaGuard.check(exact.0, accounts: exact.1, policy: policy, tokenOwners: [:]).ok)
        #expect(SolanaGuard.relayDepositIDs(exact.0) == [Data(repeating: 1, count: 32)])
        for odd in [relayDeposit + [0], relayDeposit + Array(repeating: 2, count: 32), Array(relayDeposit.dropLast())] {
            let (m, accounts) = try message(keys, [(1, [1, 0, 0], odd)])
            #expect(SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).problems.first?.contains("only deposits are allowed on Relay") == true)
            #expect(SolanaGuard.relayDepositIDs(m).isEmpty)
        }
    }

    // MARK: A limit order's deposit

    private let orderDeposit = "5P2eQoLncuFMjAmNNF4PspnAXYNaDSE2t1gb5os76Svw"
    private let sol = "nep141:sol.omft.near", usdc = "nep141:sol-5ce3bf3a31af18be40ba30f721101b4341690186.omft.near"
    private let now = ISO8601DateFormatter().date(from: "2026-11-11T12:00:00Z")!

    /// A sale of 0.1 SOL at 200 USDC as 1Click reads it back, with the swap view given.
    private func sale(_ view: [String: Any]) -> [String: String] {
        OneClick.parseOrder(["type": "orders", "id": "ord_1", "attributes": [
            "orderType": "LIMIT", "depositAddress": orderDeposit, "depositType": "ORIGIN_CHAIN", "fillStatus": "AWAITING_DEPOSIT", "baseAsset": sol,
            "quoteAsset": usdc, "quantity": "100000000", "side": "SELL", "price": "200", "recipient": me, "recipientType": "DESTINATION_CHAIN",
            "refundTo": me, "refundType": "ORIGIN_CHAIN", "confidentiality": "basic", "deadline": "2026-11-18T12:00:00.000Z",
            "appFees": [["recipient": "ihatecrypto.near", "fee": 5]], "swapView": view,
        ] as [String: Any]])!.fields
    }

    /// The deposit is the order's own number, read in one place for the check and for the send, and held to the plan's: a
    /// sale's quantity, and what was approved. No caller can hand in another beside it.
    @Test func aLimitOrdersDepositIsTheOrdersOwnHeldToThePlan() {
        func check(_ bound: [String: String], most: Decimal = 100_000_000) -> Verdict {
            OrderGuard.check(bound: bound, sell: true, base: sol, quote: usdc, quantity: "100000000", price: 200, depositAddress: orderDeposit,
                             recipient: me, refundTo: me, most: most, fee: OneClick.orderFee, deadline: now.addingTimeInterval(7 * 86_400), now: now)
        }
        let asked = sale(["swapType": "EXACT_INPUT", "amountIn": "100000000", "minAmountOut": "20000000"])
        #expect(OrderGuard.deposit(asked, sell: true) == "100000000")
        #expect(OrderGuard.deposit(["maxAmountIn": "19950000"], sell: false) == "19950000")
        #expect(check(asked).ok, "\(check(asked).problems)")
        // More than the sale's quantity, more than approved, no amount at all, not a number.
        #expect(check(sale(["swapType": "EXACT_INPUT", "amountIn": "100000001", "minAmountOut": "20000000"])).problems.contains { $0.contains("its own quantity") })
        #expect(check(asked, most: 99_999_999).problems.contains { $0.contains("more than the") })
        #expect(check(sale(["swapType": "EXACT_INPUT", "minAmountOut": "20000000"])).problems.contains { $0.contains("isn't a number of units") })
        #expect(!check(sale(["swapType": "EXACT_INPUT", "amountIn": "1e8", "minAmountOut": "20000000"])).ok)
    }

    // MARK: A Hyperliquid order's markets

    private let owner = "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955"

    private func adding(_ extra: [(String, MsgPack)], to action: MsgPack, order item: Int? = nil) -> MsgPack {
        guard case .map(var pairs) = action else { return action }
        guard let item else { return .map(pairs + extra) }
        guard let at = pairs.firstIndex(where: { $0.0 == "orders" }), case .array(var orders) = pairs[at].1, case .map(let fields) = orders[item] else { return action }
        orders[item] = .map(fields + extra)
        pairs[at].1 = .array(orders)
        return .map(pairs)
    }

    /// A session opened by an order's prompt covers the markets its orders name, which are the ones the prompt printed.
    @Test func anOrdersSessionCoversOnlyTheMarketsItsOrdersName() throws {
        let order = try HLAction.order([HLOrder(asset: 3, isBuy: true, price: 100, size: 1, reduceOnly: false, kind: .limit(tif: "Ioc"))])
        #expect(HLAction.markets(order) == [3])
        // A stray market beside the orders, nested in a field of its own, or inside an order: not in the session, and refused.
        for stray in [adding([("asset", .uint(9))], to: order), adding([("x", .map([("a", .uint(9))]))], to: order),
                      adding([("asset", .uint(9))], to: order, order: 0), adding([("a", .uint(9))], to: order, order: 0)] {
            #expect(HLAction.markets(stray) == [3])
            #expect(!HLGuard.scope(stray).contains("hl:9"))
            #expect(HLGuard.check(stray, owner: owner, recipients: []).problems.first?.contains("a field ihatecrypto's orders don't have") == true)
        }
        #expect(HLAction.strayOrderField(adding([("asset", .uint(9))], to: order)) == "asset")
        #expect(HLAction.strayOrderField(adding([("a", .uint(9))], to: order, order: 0)) == "a")
        #expect(HLAction.strayOrderField(.map([("type", .string("order")), ("orders", .array([.uint(9)]))])) == "orders")
        #expect(HLAction.strayOrderField(.map([("type", .string("order")), ("orders", .uint(9))])) == "orders")
        // A second «orders» is a field twice: the first is what the prompt and the session read.
        let twice = adding([("orders", .array([.map([("a", .uint(9))])]))], to: order)
        #expect(HLAction.markets(twice) == [3] && !HLGuard.check(twice, owner: owner, recipients: []).ok)
        // A cancel, a leverage change and a TWAP's stop read their own places too.
        #expect(HLAction.markets(adding([("asset", .uint(9)), ("x", .array([.map([("a", .uint(8))])]))], to: HLAction.cancel([(3, 77)]))) == [3])
        #expect(HLAction.markets(adding([("a", .uint(9))], to: Executor.leverageAction(asset: 3, leverage: 5))) == [3])
        #expect(HLAction.markets(adding([("asset", .uint(9))], to: HLAction.twapCancel(asset: 3, id: 1))) == [3])
        // An action the guard doesn't sign names no market, so no session covers it.
        #expect(HLAction.markets(.map([("type", .string("modify")), ("a", .uint(3)), ("asset", .uint(3))])).isEmpty)
        #expect(HLGuard.scope(.map([("type", .string("modify")), ("a", .uint(3))])).isEmpty)
    }

    /// Every action ihatecrypto's own trading makes still passes, and names its market.
    @Test func ihatecryptosOwnHyperliquidActionsPassAndNameTheirMarket() throws {
        let cloid = "0x" + String(repeating: "ab", count: 16)
        let entry = HLOrder(asset: 3, isBuy: true, price: 100, size: 1, reduceOnly: false, kind: .limit(tif: "Gtc"), cloid: cloid)
        let own: [MsgPack] = [
            try HLAction.order([entry]),
            HLAction.withBuilder(try HLAction.order([entry])),
            // An entry with its stop and take, as the executor places them, and a moved stop.
            HLAction.withBuilder(try HLAction.order([entry] + Executor.protectionOrders(asset: 3, long: true, size: 1, stop: 95, take: 110, szDecimals: 2), grouping: "normalTpsl")),
            try Executor.protectionAction(asset: 3, long: true, size: 1, stop: 95, take: nil, szDecimals: 2),
            HLAction.cancel([(3, 77), (3, 78)]),
            Executor.leverageAction(asset: 3, leverage: 5),
            try HLAction.trailingStop(asset: 3, isBuy: false, size: 1, pct: 2),
            try HLAction.twapOrder(asset: 3, isBuy: true, size: 1, minutes: 30, randomize: false),
            HLAction.twapCancel(asset: 3, id: 9),
        ]
        for action in own {
            let v = HLGuard.check(action, owner: owner, recipients: [])
            #expect(v.ok, "\(HLAction.type(action) ?? "?"): \(v.problems)")
            #expect(HLAction.markets(action) == [3], "\(HLAction.type(action) ?? "?")")
        }
        // Two markets in one order action: both named, both in the session.
        let pair = try HLAction.order([entry, HLOrder(asset: 4, isBuy: false, price: 50, size: 2, reduceOnly: true, kind: .trigger(price: 50, isMarket: true, tpsl: "sl"))])
        #expect(HLAction.markets(pair) == [3, 4])
        #expect(HLGuard.check(pair, owner: owner, recipients: []).checks.filter { $0.contains("market #") }.count == 2)
    }
}

import EVMChain
import ExecutionCore
import Foundation
import HyperliquidSigning
import IhatecryptoCore
import RelayBridge
import SignerAPI
import SolanaChain
import Synchronization
import TxGuard
import WalletCore

/// Whoever holds the keys. The app's is the signing process over XPC; the terminal check signs with the
/// test wallet's key. Both run the guard before signing, so the executor cannot talk either into more.
public protocol TradeSigner: Sendable {
    /// `accounts`: the message's full account list; `recipients`: addresses the user approved besides their own.
    func signSolana(_ wire: Data, accounts: [String], recipients: [String], tokenOwners: [String: String]) async throws -> Data
    /// Orders, cancels, leverage.
    func signHyperliquid(_ action: MsgPack, nonce: UInt64) async throws -> EVMSignature
    /// Transfers signed by the main key (sendAsset to Relay's depository); `recipients` as approved.
    func signHyperliquidUser(_ action: MsgPack, recipients: [String]) async throws -> EVMSignature
    /// Relay's binding of a Hyperliquid deposit to an order.
    func signRelayMapping(wallet: String, depositor: String, id: Data, nonce: UInt64) async throws -> EVMSignature
    /// An EIP-1559 transaction; the signer decodes the calldata itself (no unlimited approvals, no transfers to others).
    /// `recipients`: addresses the user approved for a token transfer (from the address book), besides their own.
    func signEVM(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                 to: String, data: Data, recipients: [String]) async throws -> Data
    /// Whether `signEVMBatch` signs: the signing process and the terminal's test key do; a Ledger doesn't.
    var signsBatches: Bool { get }
    /// `calls` as one EIP-7702 transaction from and to the wallet (Batch7702); each call is held to signEVM's rules.
    func signEVMBatch(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                      calls: [Batch7702.Call], recipients: [String]) async throws -> Data
    /// A contract call carrying `value` wei of the network's own coin: the signer lets it go only where the coins come back
    /// to this wallet (EVMCall.returnsCoins: a wrap into the network's WETH, a v4 swap of native ETH), or to `recipients`.
    func signEVMPayable(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                        to: String, value: UInt64, data: Data, recipients: [String]) async throws -> Data
    /// The network's own coin (ETH, POL): `value` wei to `to`, which must be among `recipients`; no calldata.
    func signEVMTransfer(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                         to: String, value: UInt64, recipients: [String]) async throws -> Data
    /// Native NEAR into a 1Click deposit: the signer builds the one wrap.near transaction itself
    /// (`NearTransaction.intentDeposit`) and returns it signed, in borsh.
    func signNearIntentDeposit(amount: UInt128, depositAddress: String, nonce: UInt64, blockHash: Data) async throws -> Data
    /// A native NEAR transfer of exactly `amount` yocto to `receiver`, which must be among `recipients` (saved addresses).
    func signNearTransfer(amount: UInt128, receiver: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data
    /// Deletes the wallet's NEAR account; NEAR sends all that is on it to `beneficiary` (one of `recipients`).
    func signNearDeleteAccount(beneficiary: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data
    /// Native bitcoin from the wallet's bc1q… address: the signer builds the transaction from `coins` (the transactions
    /// that made them) — `amount` sat to `to`, one of `recipients` (nil = all less the fee), the rest back to itself — at
    /// `feeRate` sat/vB, and returns it signed.
    func signBitcoin(coins: [BitcoinCoin], to: String, amount: UInt64?, feeRate: UInt64, recipients: [String]) async throws -> Data
    /// A higher fee for the wallet's own waiting send `original` (BIP-125): the same coins and recipients, the fee from its change.
    func bumpBitcoin(original: Data, coins: [BitcoinCoin], feeRate: UInt64) async throws -> Data
    /// This key's owner signature on a move out of a Safe multisig (Safe.refusal holds: a plain payment, money only to
    /// `recipients`, the signer's own address or the multisig).
    func signSafeMove(_ move: Safe.Move, recipients: [String]) async throws -> EVMSignature
    /// A transaction someone else pays the fee for and signs first (`sponsor`: Jupiter's gasless swap); our wallet signs second.
    func signSolanaSponsored(_ wire: Data, accounts: [String], tokenOwners: [String: String], sponsor: String) async throws -> Data
    /// Dollars Relay takes by signature (Permit3009): its solver pays the network fee.
    func signReceiveAuthorization(_ permit: Permit3009) async throws -> EVMSignature
    /// The same on Relay's v3.2 proxy: the MulticallAuthorization's signature, then the EIP-3009 one.
    func signRelayMulticallPermit(_ m: RelayMulticallPermit) async throws -> [EVMSignature]
    /// A zero-fee dollar transfer BNB Chain's paymaster pays the gas for; `to` among `recipients`. The raw transaction.
    func signSponsoredTransfer(_ t: SponsoredTransfer, recipients: [String]) async throws -> Data
    /// A Relay order handed to the signer before the deposit that names it: the signer checks whom it pays.
    func registerRelayOrder(_ order: Data) async throws
}

extension TradeSigner {
    public var signsBatches: Bool { false }
    /// A signer that signs on its own screen (a Ledger) or in a test has nothing to check ahead.
    public func registerRelayOrder(_ order: Data) async throws {}
    public func signSolanaSponsored(_ wire: Data, accounts: [String], tokenOwners: [String: String], sponsor: String) async throws -> Data {
        throw ExecutionError("This signer doesn't sign a transaction someone else pays for: add a little SOL instead.")
    }
    public func signReceiveAuthorization(_ permit: Permit3009) async throws -> EVMSignature {
        throw ExecutionError("This signer doesn't pay by signature: add a little of the network's coin for gas instead.")
    }
    public func signRelayMulticallPermit(_ m: RelayMulticallPermit) async throws -> [EVMSignature] {
        throw ExecutionError("This signer doesn't pay by signature: add a little of the network's coin for gas instead.")
    }
    public func signSponsoredTransfer(_ t: SponsoredTransfer, recipients: [String]) async throws -> Data {
        throw ExecutionError("This signer doesn't send a zero-fee transfer: add a little BNB for gas instead.")
    }
    public func signSafeMove(_ move: Safe.Move, recipients: [String]) async throws -> EVMSignature {
        throw ExecutionError("This signer doesn't sign multisig moves.")
    }
    public func signEVMBatch(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                             calls: [Batch7702.Call], recipients: [String]) async throws -> Data {
        throw ExecutionError("This signer doesn't sign batched calls.")
    }
    public func signEVMTransfer(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                                to: String, value: UInt64, recipients: [String]) async throws -> Data {
        throw ExecutionError("Sending a network's own coin is signed in the ihatecrypto app.")
    }
    public func signEVMPayable(chainId: UInt64, nonce: UInt64, maxPriorityFee: UInt64, maxFee: UInt64, gasLimit: UInt64,
                               to: String, value: UInt64, data: Data, recipients: [String]) async throws -> Data {
        throw ExecutionError("This signer doesn't send the network's own coin into a contract: swap from its wrapped token (WETH) instead.")
    }
    public func signNearTransfer(amount: UInt128, receiver: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data {
        throw ExecutionError("NEAR transfers are signed in the ihatecrypto app.")
    }
    public func signNearDeleteAccount(beneficiary: String, recipients: [String], nonce: UInt64, blockHash: Data) async throws -> Data {
        throw ExecutionError("Closing the NEAR account is signed in the ihatecrypto app.")
    }
    public func signBitcoin(coins: [BitcoinCoin], to: String, amount: UInt64?, feeRate: UInt64, recipients: [String]) async throws -> Data {
        throw ExecutionError("Bitcoin is signed in the ihatecrypto app.")
    }
    public func bumpBitcoin(original: Data, coins: [BitcoinCoin], feeRate: UInt64) async throws -> Data {
        throw ExecutionError("Bitcoin is signed in the ihatecrypto app.")
    }
}

public struct TradeWallet: Sendable {
    public let solana: String
    public let evm: String
    public init(solana: String, evm: String) {
        self.solana = solana
        self.evm = evm
    }
}

public struct ExecutionError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// The guard, the signer or a scam check stopped a move: something in it is not what it should be. Nothing is offered
/// around it (Workspace.explainFailure), unlike a move that only lacked money or a route.
public struct GuardStop: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A move that would lose more than ihatecrypto lets one lose by itself — 3% of it, 15¢ on a small one, $1 at most (5%
/// for gas): stopped before anything is signed, with the numbers, so the user can take it anyway («Send anyway»).
public struct CostlyMove: LocalizedError, Sendable {
    public let lost: Decimal
    public let paid: Decimal
    /// Who keeps it: «Relay», «Relay's swap».
    public let what: String
    /// Its own words, where the loss isn't a share the move keeps: Kamino's first-deposit rent comes on top, in SOL.
    var words: String?
    /// A swap's price impact (0…1) when that's what stopped it: «Send anyway» takes that impact, not a dollar loss.
    public var impact: Decimal?
    /// The part of what goes in that moves the price only about 1% («160,000 WIF»), for a card.
    public var part: (amount: Decimal, symbol: String)?
    public var errorDescription: String? {
        words ?? "\(what) keeps ≈ \(Fmt.usd(lost)) of \(Fmt.usd(paid)) (\(Fmt.num(lost / max(paid, Decimal(string: "0.01")!) * 100, maxFraction: 0))%): "
            + "more than a move may lose on its own. Nothing was signed."
    }
}

/// Runs an approved plan on mainnet: bridge if the trading balance is short, leverage, entry, stop and take,
/// then checks on the exchange that the position is protected. A position is never left without its stop:
/// if the stop cannot be placed, the position is closed at once.
public actor Executor {
    let wallet: TradeWallet
    let signer: any TradeSigner
    let journal: Journal
    let rpc: SolanaRPC
    let report: @Sendable (String) -> Void
    /// A Jupiter swap that went through: from, to, how much went in and how much arrived (the app keeps spot costs).
    let swapped: (@Sendable (SpotAsset, SpotAsset, Decimal, Decimal) -> Void)?
    /// A token bought (+tokens, for dollars) or sold (−tokens) on an EVM network, under «chain:contract» (Holding.id), so
    /// the P/L knows what a Relay buy cost: its money and its tokens are two transactions the chain can't pair.
    let traded: (@Sendable (String, Decimal, Decimal) -> Void)?
    /// The user confirmed this move in the window: it may ask them to approve ihatecrypto's fee (prepareFee). A scheduled
    /// task's run never asks; its orders carry the fee only once the account approved it.
    let askFee: Bool
    private var lastNonce: UInt64 = 0
    /// The fee this account lets ihatecrypto take (maxBuilderFee), read once per move; nil when it couldn't be read.
    private var allowed: UInt64?
    private var allowedRead = false
    /// Accounts whose referral was looked at in this run of the app: once each.
    static let referralLooked = Mutex<Set<String>>([])
    /// «chainId:address» → the nonce after that wallet's last confirmed transaction there, across moves (nextNonce).
    static let evmNonces = Mutex<[String: UInt64]>([:])

    /// Worst price accepted for a market entry or exit, from the mark.
    /// Smallest bridge worth its fee (Relay ≈ $0.02 flat).
    static let minBridgeUSDC: Decimal = 2

    /// What a plan brings to Hyperliquid. A little over its need: the entry may fill up to 1% worse than the mark the
    /// plan used. A tiny top-up would pay about as much in bridge fees as it moves (and the guard refuses that), so at
    /// least `minBridgeUSDC` when Solana has it; the rest stays free on Hyperliquid. The plan's card quotes the same
    /// number: it once showed 0.05 USDC while 2 were signed, and the second check flagged the difference.
    public static func bridgeArrive(need: Decimal, margin: Decimal, solanaUSDC: Decimal?) -> Decimal {
        var arrive = (need + margin * slippage).rounded(2, .up)
        if arrive < minBridgeUSDC, let onSolana = solanaUSDC {
            arrive = max(arrive, min(minBridgeUSDC, (onSolana - Decimal(string: "0.05")!).rounded(2, .down)))
        }
        return arrive
    }
    static let slippage = Decimal(string: "0.01")!

    /// Dollars the user agreed to lose on this run: «Send anyway» on a move the cap stopped (CostlyMove).
    @TaskLocal public static var lossAccepted: Decimal = 0

    /// What a move may lose: up to `cap` by itself, up to what the user accepted with «Send anyway»; past both it stops.
    static func checkLoss(_ lost: Decimal, paid: Decimal, cap: Decimal, what: String) throws {
        guard lost > cap, lost > lossAccepted else { return }
        throw CostlyMove(lost: lost, paid: paid, what: what)
    }

    /// How far a swap may move the price on its own. Past it (and past $1), it stops before anything is signed and asks:
    /// a part now, the whole anyway, or nothing (2026-10-24: someone lost $340k selling a memecoin in one go).
    static let impactCap = Decimal(string: "0.02")!
    /// The price impact the user took with «Send anyway» on a swap that impactCap stopped; the dollar caps stay as they are.
    @TaskLocal public static var impactAccepted: Decimal = 0
    /// A JupiterZ fill is taken even when the pools give more: only the Dev copy's `-jupiterZFirst YES` sets it, for a
    /// live run of that signed path on test sizes (where its fee makes it the worse). Every check still runs.
    nonisolated(unsafe) public static var jupiterZFirst = false
    /// A swap's impact that reaches checkImpact counts as at least 3% and its dollars don't matter (Solana's swaps; an EVM
    /// route under impactCap stops before it): only the Dev copy's `-impactStopTest YES` sets it, for a live run of the
    /// stop's cards (a part now, the whole anyway, nothing) on test sizes.
    nonisolated(unsafe) public static var impactStopTest = false
    /// A limit entry goes in through the market (0.3% past the mark), so it fills at once, and the stop its group armed
    /// counts as unconfirmed: only the Dev copy's `-limitFillTest YES` sets it, for a live run of the stop placed again.
    nonisolated(unsafe) public static var limitFillTest = false
    /// A Jupiter swap that went through reads no balance after it, as when the node throttles that read: only the Dev
    /// copy's `-swapTailTest YES` sets it, for a live run of what the chat says then (Workspace.wentThrough).
    nonisolated(unsafe) public static var swapTailTest = false
    /// This many stop moves fail before anything is sent: only the Dev copy's `-stopMoveFailTest N` sets it, for a live run
    /// of the guardian's breakeven tried again (Workspace.guardPositions).
    nonisolated(unsafe) public static var stopMoveFailTest = 0

    /// Stops a swap whose price impact (0…1) is past `impactCap` and what was accepted: `paid` is what goes in, in USD at
    /// the market price (0 = nobody prices it: the impact alone decides), `amount` the same in the input's own units
    /// («all» as the number it is), for the part that moves the price ≈ 1%. `signed`: what already went (a bridge, gas)
    /// and where the money waits — then it's a plain refusal, since «Nothing was signed» would be untrue.
    static func checkImpact(_ impact: Decimal, paid: Decimal, amount: Decimal, symbol: String, venue: String, signed: String? = nil) throws {
        let impact = impactStopTest ? max(impact, Decimal(string: "0.03")!) : impact, lost = paid * impact
        guard impact > impactCap, impact > impactAccepted, impactStopTest || paid == 0 || lost > 1 else { return }
        // ponytail: impact grows about in step with size; the part is quoted and checked again when it runs.
        let share = amount * Decimal(string: "0.01")! / impact, part = share.rounded(share < 10 ? 6 : 0, .down)
        let words = "At once, this moves \(venue)'s price by \(Fmt.num((impact * 100).rounded(1, .plain)))%"
            + (paid > 0 ? ": ≈ \(Fmt.usd(lost)) of \(Fmt.usd(paid)) lost to the thin market. " : ", and nobody prices \(symbol) to say it in dollars. ")
            + (part > 0 ? "\(Fmt.num(part, maxFraction: 6)) \(symbol) at a time moves it about 1%. " : "")
        if let signed { throw ExecutionError(words + signed) }
        throw CostlyMove(lost: lost, paid: paid, what: venue, words: words + "Nothing was signed.", impact: impact, part: part > 0 ? (part, symbol) : nil)
    }
    /// Market stop and take fill up to this far past the trigger, as Hyperliquid's own interface does.
    static let triggerSlippage = Decimal(string: "0.1")!

    public init(wallet: TradeWallet, signer: any TradeSigner, journal: Journal, rpc: SolanaRPC = SolanaRPC(), askFee: Bool = false,
                report: @escaping @Sendable (String) -> Void, swapped: (@Sendable (SpotAsset, SpotAsset, Decimal, Decimal) -> Void)? = nil,
                traded: (@Sendable (String, Decimal, Decimal) -> Void)? = nil) {
        self.wallet = wallet
        self.askFee = askFee
        self.signer = signer
        self.journal = journal
        self.rpc = rpc
        self.report = report
        self.swapped = swapped
        self.traded = traded
    }

    public struct Opened: Sendable {
        public let asset: String
        public let size: Decimal
        public let entry: Decimal
        public let stop: Decimal
        public let take: Decimal?
        /// A limit entry still waiting on the book; its stop and take switch on when it fills.
        public var pending = false
        /// First partial take (half at 1R), when the plan asked for one.
        public var partialTake: Decimal?
        /// The plan's trailing stop went on the exchange, which moves it from now on; false leaves it to the app.
        public var trailingOnExchange = false
        /// The entry runs as this TWAP on the exchange; `size` is what it buys in all, `entry` its first part's price.
        public var twapId: UInt64?
    }

    /// What a try at the half at 1R came to: on the book, not yet (the limit is only partly filled), or skipped (under $10).
    public enum PartialTake: Equatable, Sendable { case placed(Decimal), waiting, skipped }

    /// The bridge transaction exactly as it will be signed, with its simulated effect.
    public struct BridgeStep: Sendable {
        public let requestId: String
        public let unsigned: Data
        public let accounts: [String]
        public let tokenOwners: [String: String]
        public let lastValid: UInt64
        public let spend: Decimal
        public let arriving: Decimal
        public let feesUSD: String
        /// Where the USDC goes: Hyperliquid for trades, Base for Aave.
        public var chain: UInt64 = Relay.Chain.hyperliquid
        /// Part of the fee that is Hyperliquid's one-time charge for opening the account; 0 for an existing one.
        public var opening: Decimal = 0
        /// The journal's words for the order, when it isn't Solana's USDC (a cross-network swap).
        public var note: String?
        /// The card the deposit's signature is held to at the signer (what goes in, at most, for the order's payee).
        public var cap: SignerCap?
    }

    /// Everything the user confirms: what will be signed, in order, and what it does to each balance.
    public struct Prepared: Sendable {
        public let intent: TradeIntent
        public let market: Market
        public let sizing: Sizing
        public let leverage: Int
        public let bridge: BridgeStep?
        /// USDC to move from the main Hyperliquid balance to a HIP-3 exchange's margin («xyz»).
        public var dexTransfer: (dex: String, usdc: Decimal)?
        /// Solana was short: this much USDC goes straight from an EVM network to Hyperliquid instead of `bridge`.
        public var fundFrom: (net: EVMNetwork, usdc: Decimal)?
        /// A new Hyperliquid account opened through NEAR Intents' 1Click instead of `bridge`, as the user chose: USDC units
        /// sent from Solana and what 1Click's quote lands.
        public var openVia1Click: (units: UInt64, arriving: Decimal)?
        /// «Solana USDC: 5.80 → 3.75 (−2.05)», one line per balance.
        public let changes: [String]
        /// One line per signature, in order.
        public let steps: [String]
        public let preparedAt: Date
        /// The first trade asks to approve ihatecrypto's fee: one signature more than the plan's steps.
        public var asksFee = false
        /// The risk limits this plan breaks, in the rules' words, when the policy asks or warns instead of blocking.
        public var overLimit: [String] = []
        /// «Ask me»: nothing is signed until the user ticks that they accept the loss at the stop (`accepted`).
        public var mustAccept = false
        public var accepted = false
        /// The plan's leverage is past the person's cap: it's sent before the entry even when the market has it already,
        /// so the signer asks for it in person each time.
        public var leverageOverCap = false

        /// The bridge transaction's blockhash lives about a minute; after that the preview is redone.
        public var isFresh: Bool { Date().timeIntervalSince(preparedAt) < 45 }
    }

    // MARK: Prepare

    /// The capital the risk rules measure: the Hyperliquid accounts and Solana's USDC as read now, plus what the plan
    /// counted beyond them (which holds the EVM networks' USDC already). Without the plan's number, the EVM USDC read here.
    public static func riskCapital(hyperliquid: Decimal, solanaUSDC: Decimal, evmUSDC: Decimal, elsewhere: Decimal?) -> Decimal {
        hyperliquid + solanaUSDC + (elsewhere ?? evmUSDC)
    }

    /// Fresh prices and balances, the bridge quote and transaction, and a simulation of it. Nothing is signed.
    /// The risk rules are applied here too, on fresh balances: the UI showing a green plan is not enough.
    /// `openVia1Click`: a new Hyperliquid account opens through NEAR Intents (2–4 min, no opening fee) instead of Relay.
    /// `spot`: what the wallet holds of each market's coin (Hedge.spot), which sizes a hedge and covers shorts in the risk rules.
    /// `capitalElsewhere`: the capital the plan counted beyond the Hyperliquid accounts and Solana's USDC (tokens, vaults,
    /// USDC on EVM networks, loans), so the rules measure against the plan's own number with those three read fresh. Without
    /// it only Hyperliquid and USDC count, and the plan said «rules met» at $39.41 while this refused at $16.05.
    public func prepare(_ requested: TradeIntent, policy: RiskPolicy = RiskPolicy(), openVia1Click: Bool = false,
                        spot: [String: Decimal] = [:], capitalElsewhere: Decimal? = nil) async throws -> Prepared {
        let markets = try await Hyperliquid.markets()
        guard var market = markets[requested.asset], market.index >= 0 else { throw ExecutionError("No \(requested.asset) market on Hyperliquid.") }
        market.atrPct = try? await Hyperliquid.atrPct(coin: market.name)
        let hl = try await Hyperliquid.balance(user: wallet.evm)
        let solanaUSDC = Decimal(try await rpc.tokenBalance(owner: wallet.solana, mint: Relay.Currency.solanaUSDC)) / 1_000_000
        var dexes: Decimal = 0
        for dex in Hyperliquid.hip3Dexes { dexes += (try? await Hyperliquid.dexBalance(user: wallet.evm, dex: dex).accountValue) ?? 0 }
        // Idle USDC on the EVM networks is capital too, and the trade can be paid from it when Solana is short.
        var held: [String: Decimal] = [:]
        for net in EVMNetwork.searched {
            held[net.key] = (try? await net.usdcBalance(wallet.evm)).map { Decimal($0) / 1_000_000 }
        }
        let equity = Self.riskCapital(hyperliquid: hl.accountValue + dexes, solanaUSDC: solanaUSDC, evmUSDC: held.values.reduce(0, +),
                                      elsewhere: capitalElsewhere)
        var spot = spot
        // The coins a hedge covers, read again where it's cheap: sold a moment ago, they'd leave the short uncovered.
        // ponytail: only SOL is re-read; other coins come from the app's last refresh.
        if requested.isHedge, market.name == "SOL" {
            spot["SOL"] = min(spot["SOL"] ?? 0, Decimal(try await rpc.balance(wallet.solana)) / 1_000_000_000)
        }
        let intent = Plan.resolve(requested, market: market, equity: equity, policy: policy,
                                  spot: requested.isHedge ? spot[market.name] ?? 0 : nil).intent
        let evaluation = Plan.evaluate(intent, market: market)
        guard evaluation.missing.isEmpty, evaluation.problem == nil, let sizing = evaluation.sizing, intent.stopPct != nil else {
            throw ExecutionError(evaluation.problem ?? "The plan isn't ready: missing \(evaluation.missing.joined(separator: ", ")).")
        }
        // One plan per asset: a second entry would merge into the open position and its stop.
        let positions = try await HyperliquidAccount.positions(wallet.evm).filter { $0.size != 0 }
        let orders = try await HyperliquidAccount.openOrders(wallet.evm)
        if positions.contains(where: { $0.coin == market.name }) || orders.contains(where: { $0.coin == market.name }) {
            throw ExecutionError("There's already a position or order on \(market.name). Manage it in chat («stop to breakeven», «close half», «cancel the limit») or pick another asset.")
        }
        let twaps = try await HyperliquidAccount.runningTwaps(wallet.evm)
        if twaps.contains(where: { $0.coin == market.name }) {
            throw ExecutionError("A TWAP is still running on \(market.name). «cancel the TWAP» stops it, or pick another asset.")
        }
        let openRisk = HyperliquidAccount.riskAtStops(positions: positions, orders: orders, spot: spot)
            .flatMap { at in HyperliquidAccount.twapRisk(twaps, positions: positions, orders: orders, marks: markets.mapValues(\.markPx)).map { at + $0 } }
        let advice = RiskRules.check(intent, sizing, market: market, equity: equity, policy: policy, openRisk: openRisk)
        let blocked = advice.filter { $0.level == .block }
        guard blocked.isEmpty else { throw ExecutionError(blocked.map(\.text).joined(separator: " ")) }
        let overLimit = advice.filter(\.overLimit).map(\.text)
        let leverage = NSDecimalNumber(decimal: intent.leverage ?? 1).intValue

        // HIP-3 markets («xyz:CL») keep margin on their own exchange: what is free there counts, and the rest
        // moves over from the main balance before the order. A unified account trades them all from its one balance.
        var dexFree: Decimal = 0
        if let dex = market.dex { dexFree = try await Hyperliquid.dexBalance(user: wallet.evm, dex: dex).withdrawable }
        var dexTransfer: (dex: String, usdc: Decimal)?
        if let dex = market.dex, !hl.unified {
            let needed = sizing.margin * (1 + Self.slippage) + sizing.feesUSD
            if needed > dexFree { dexTransfer = (dex, (needed - dexFree).rounded(2, .up)) }
        }
        var amount: Bridge.Amount?
        if let usdc = intent.amountUSDC {
            amount = .send(usdc)
        } else if let need = Plan.bridgeNeed(intent, evaluation, hlWithdrawable: hl.withdrawable + dexFree, mark: market.markPx) {
            var arrive = Self.bridgeArrive(need: need, margin: sizing.margin, solanaUSDC: nil)
            if arrive < Self.minBridgeUSDC {
                let onSolana = Decimal(try await rpc.tokenBalance(owner: wallet.solana, mint: Relay.Currency.solanaUSDC)) / 1_000_000
                arrive = Self.bridgeArrive(need: need, margin: sizing.margin, solanaUSDC: onSolana)
            }
            amount = .arrive(arrive)
        }
        var prepared: (step: BridgeStep, changes: [String])?
        var fund: (net: EVMNetwork, usdc: Decimal, quote: BridgeQuote, gas: Bool, have: Decimal)?
        var opening: (units: UInt64, arriving: Decimal)?
        if let amount {
            // Solana first. Short there, the money goes straight from an EVM network that holds it — the same choice,
            // from the same dry quote, as the plan's card.
            let newAccount = (try? await Hyperliquid.isNewAccount(wallet.evm)) ?? false
            let viaSolana = switch amount {
            case .send(let v): v
            case .arrive: try await Bridge.dryQuote(amount, newAccount: newAccount).amountIn
            }
            if viaSolana > solanaUSDC, let net = EVMNetwork.funding(viaSolana, held: { held[$0] }) {
                let q = try await Bridge.dryQuote(.send(viaSolana), newAccount: newAccount, from: (net.relayChain, net.usdc, net.usdcDecimals))
                // No gas coin there: a little comes from Solana first (ensureEVM), which needs half a dollar there.
                let gas = net.feeToken == nil ? try await net.rpc.balance(wallet.evm) >= net.gasFloor : true
                guard gas || solanaUSDC >= Decimal(string: "0.7")! else {
                    throw ExecutionError("\(net.name) has the USDC but no \(net.gasCoin) for gas, and Solana has too little USDC to bring it. Send a little \(net.gasCoin) to \(net.name) or USDC to Solana.")
                }
                fund = (net, viaSolana, q, gas, held[net.key] ?? 0)
            } else if newAccount, openVia1Click {
                opening = try await oneClickOpening(amount, solanaUSDC: solanaUSDC)
            } else {
                prepared = try await prepareBridge(amount)
            }
        }
        let bridge = prepared?.step
        var changes = prepared?.changes ?? []
        var steps: [String] = []
        if let b = bridge {
            steps.append("Relay bridge: \(Fmt.num(b.spend)) USDC from Solana → \(Fmt.num(b.arriving)) USDC on Hyperliquid, fee \(Decimal(string: b.feesUSD).map { Fmt.usd($0) } ?? "$" + b.feesUSD)"
                         + (b.opening > 0 ? ", of it \(Fmt.usd(b.opening)) once for opening your Hyperliquid account." : "."))
        }
        if let f = fund {
            if !f.gas { steps.append("\(f.net.gasCoin) for gas on \(f.net.name) first: 0.5 USDC from Solana over Relay, the \(f.net.gasCoin) arrives with it.") }
            steps.append("Relay bridge straight from \(f.net.name): approve exactly \(Fmt.num(f.usdc)) USDC, then Relay's deposit → ≈ \(Fmt.num(f.quote.amountOut)) USDC on Hyperliquid, "
                         + "fee ≈ \(Fmt.usd(f.quote.amountIn - f.quote.amountOut)). Solana has \(Fmt.num(solanaUSDC)) USDC, less than the trade needs.")
            changes.append("\(f.net.name) USDC: \(Fmt.num(f.have)) → \(Fmt.num(f.have - f.usdc)) (−\(Fmt.num(f.usdc))).")
        }
        if let o = opening {
            let send = Decimal(o.units) / 1_000_000
            steps.append("NEAR Intents opens your Hyperliquid account: \(Fmt.num(send)) USDC from Solana → ≈ \(Fmt.num(o.arriving)) USDC on Hyperliquid, "
                         + "fee \(Fmt.usd(send - o.arriving)), no opening fee. Usually 2–4 min, the trade waits for it and re-checks the price.")
            changes.append("Solana USDC: \(Fmt.num(solanaUSDC)) → \(Fmt.num(solanaUSDC - send)) (−\(Fmt.num(send))).")
        }
        let arriving = bridge?.arriving ?? fund?.quote.amountOut ?? opening?.arriving ?? 0
        let side = intent.side == .long ? "Long" : "Short"
        if let t = dexTransfer {
            steps.append("Transfer \(Fmt.num(t.usdc)) USDC from the main Hyperliquid balance to the \(t.dex) exchange — its markets have their own margin.")
            changes.append("Hyperliquid \(t.dex), free: \(Fmt.usd(dexFree)) → \(Fmt.usd(dexFree + t.usdc)) before entry.")
        }
        // ihatecrypto's fee is asked for once, here, by the signer; it stays off a card where Hyperliquid has it approved.
        let fee = askFee ? await allowedFee() : nil
        let asksFee = fee.map { $0 < HLBuilder.fee } == true
        if asksFee {
            steps.append("Approve ihatecrypto's fee once: \(HLBuilder.rate) of each Hyperliquid trade, on top of the exchange's own. Settings › Wallet › Hyperliquid can take it back.")
        }
        // Hyperliquid keeps a market's leverage: one set already isn't signed again, so it's no line of what will be
        // signed (`execute` reads it again). Past the person's cap it's always sent: the signer asks in person for it.
        let overCap = Decimal(leverage) > policy.maxLeverage
        let leverageSet = overCap ? nil : await HyperliquidAccount.isolatedLeverage(wallet.evm, coin: market.name)
        if leverageSet != leverage { steps.append("Leverage \(leverage)×, isolated margin.") }
        if let minutes = intent.twapMinutes {
            steps.append("TWAP on Hyperliquid: \(intent.side == .long ? "buy" : "sell") \(Fmt.num(sizing.size, maxFraction: market.szDecimals)) \(market.name) over \(TradeIntent.duration(minutes)), "
                + "parts at the market every 30 s or more, each within 3% of the price, \(intent.twapRandomize == true ? "sizes randomized ±20%" : "equal sizes"). "
                + "ihatecrypto's \(HLBuilder.rate) isn't charged on it: Hyperliquid's TWAP takes no builder fee.")
            steps.append("Stop \(Fmt.pct(intent.stopPct ?? 0))\(intent.takePct.map { " and take-profit \(Fmt.pct($0))" } ?? "") from the first part's price, on the exchange for the whole position, once that part fills. «cancel the TWAP» stops the rest, "
                + "and ihatecrypto stops it if the stop or take fires first or the loss at the stop grows past 1.5 × the plan's, "
                + "keeping the Mac awake while it runs. A closed lid, a quit app or a locked trading key leave it unwatched.")
        } else if let limit = intent.entryPx {
            steps.append("\(side) \(Fmt.num(sizing.size, maxFraction: market.szDecimals)) \(market.name) as a limit at \(Fmt.price(HLAction.price(limit, szDecimals: market.szDecimals))) (now \(Fmt.price(market.markPx))), waiting on the exchange, with stop −\(Fmt.pct(intent.stopPct ?? 0))\(intent.takePct.map { " and take-profit +\(Fmt.pct($0))" } ?? ""), active once it fills.")
        } else {
            steps.append("\(side) \(Fmt.num(sizing.size, maxFraction: market.szDecimals)) \(market.name) at market, no worse than \(Fmt.price(HLAction.price(market.markPx * (intent.side == .long ? 1 + Self.slippage : 1 - Self.slippage), szDecimals: market.szDecimals))).")
            steps.append(intent.isHedge
                ? "Stop \(Fmt.pct(intent.stopPct ?? 0)) above the entry price, on the exchange: it only closes the hedge before liquidation. No take-profit."
                : "Stop \(Fmt.pct(intent.stopPct ?? 0))\(intent.takePct.map { " and take-profit \(Fmt.pct($0))" } ?? "") from the entry price (\(intent.side == .long ? "stop below, take above" : "stop above, take below")), on the exchange.")
        }
        if intent.partialTake == true, intent.entryPx == nil { steps.append("Partial take-profit: half the position at 1R, as a separate order on the exchange, then the stop moves to breakeven.") }
        if let trail = intent.trailingPct {
            steps.append(intent.entryPx == nil
                ? "Trailing stop \(Fmt.pct(trail)) on the exchange after the entry, reduce-only: Hyperliquid moves it behind the best price, with ihatecrypto closed too."
                : "Trailing \(Fmt.pct(trail)): ihatecrypto moves the stop once the limit fills, while the app is open (each move is a signature).")
        }
        changes.append("Hyperliquid, free: \(Fmt.usd(hl.withdrawable)) → ≈ \(Fmt.usd(hl.withdrawable + arriving - sizing.margin - sizing.feesUSD / 2)) (margin \(Fmt.usd(sizing.margin)) goes into the position).")
        changes.append(intent.isHedge
            ? "Position: short \(Fmt.num(sizing.size, maxFraction: market.szDecimals)) \(market.name), a hedge of the \(market.name) the wallet holds. Net of them it costs ≈ \(Fmt.usd(sizing.feesUSD)) in fees."
            : "Position: \(side.lowercased()) \(Fmt.num(sizing.size, maxFraction: market.szDecimals)) \(market.name), at the stop ≈ −\(Fmt.usd(sizing.lossAtStopUSD))\(sizing.profitAtTakeUSD.map { ", at the take ≈ +\(Fmt.usd($0))" } ?? "").")
        var p = Prepared(intent: intent, market: market, sizing: sizing, leverage: leverage, bridge: bridge,
                         changes: changes, steps: steps, preparedAt: Date())
        p.dexTransfer = dexTransfer
        p.fundFrom = fund.map { ($0.net, $0.usdc) }
        p.openVia1Click = opening
        p.asksFee = asksFee
        p.overLimit = overLimit
        p.mustAccept = policy.limitMode == .ask && !overLimit.isEmpty
        p.leverageOverCap = overCap
        return p
    }

    /// The USDC from Solana that opens a new Hyperliquid account through 1Click, and what its quote lands.
    func oneClickOpening(_ amount: Bridge.Amount, solanaUSDC: Decimal) async throws -> (units: UInt64, arriving: Decimal) {
        let send: Decimal = switch amount {
        case .send(let v): v
        case .arrive: try await Bridge.oneClickQuote(amount).amountIn
        }
        guard send <= solanaUSDC else {
            throw ExecutionError("Solana has \(Fmt.num(solanaUSDC)) USDC, opening through NEAR Intents needs \(Fmt.num(send)). Nothing was signed.")
        }
        let units = NSDecimalNumber(decimal: (send * 1_000_000).rounded(0, .up)).uint64Value
        guard let q = await oneClickQuote(from: nil, to: "hyperliquid", units: units), let out = Decimal(string: q.amountOutFormatted), out > 0 else {
            throw ExecutionError("NEAR Intents didn't quote Solana → Hyperliquid just now. Nothing was signed, Relay can open it instead.")
        }
        return (units, out)
    }

    // MARK: Open

    /// Signs and sends what `prepare` showed. Prices may move inside the approved limits; outside them it stops.
    public func execute(_ p: Prepared) async throws -> Opened {
        guard p.isFresh else { throw ExecutionError("This confirmation is stale: the numbers need a refresh.") }
        guard !p.mustAccept || p.accepted else { throw ExecutionError("Over your risk limit: tick that you accept the loss at the stop first. Nothing was signed.") }
        var market = try await Hyperliquid.markets()[p.market.name] ?? p.market
        guard abs(market.markPx - p.market.markPx) / p.market.markPx <= Self.slippage else {
            throw ExecutionError("\(market.name) moved more than 1% since you confirmed. Nothing was signed.")
        }
        let long = p.intent.side == .long
        if let b = p.bridge { try await sendBridge(b) }
        if let o = p.openVia1Click {
            let got = try await oneClickMove(from: nil, to: "hyperliquid", units: o.units, compared: o.arriving, label: "USDC that opens Hyperliquid")
            report("\(Fmt.num(got)) USDC are on Hyperliquid: the account is open.")
            // Minutes have passed: the entry goes in only at the price confirmed.
            market = try await Hyperliquid.markets()[p.market.name] ?? market
            guard abs(market.markPx - p.market.markPx) / p.market.markPx <= Self.slippage else {
                throw ExecutionError("\(market.name) moved more than 1% while the USDC travelled. No trade, the money is on your Hyperliquid balance.")
            }
        }
        if let f = p.fundFrom {
            try await ensureEVM(f.net, usdc: 0)
            report(try await bridge(f.net, to: nil, hyperliquid: true, usdc: f.usdc))
        }
        if let t = p.dexTransfer { try await moveMargin(from: "", to: t.dex, usdc: t.usdc) }
        try await prepareFee()

        // Hyperliquid keeps a market's leverage: it's signed again only when it differs, so an entry the main key signs
        // is one prompt, not two. No answer reads as «differs», and leverage past the person's cap is always sent.
        let leverageSet = p.leverageOverCap ? nil : await HyperliquidAccount.isolatedLeverage(wallet.evm, coin: p.market.name)
        if leverageSet != p.leverage {
            let lev = try await post(Self.leverageAction(asset: p.market.index, leverage: p.leverage), label: "leverage")
            guard case .ok = lev else { throw ExecutionError("Hyperliquid rejected leverage \(p.leverage)×: \(lev).") }
        }
        report("Leverage \(p.leverage)×, isolated margin.")

        if let minutes = p.intent.twapMinutes { return try await runTwap(p, market: market, minutes: minutes) }
        if let limit = p.intent.entryPx { return try await placeLimit(p, market: market, limit: limit) }

        let entryPx = Self.entryLimit(card: p.market.markPx, now: market.markPx, long: long, szDecimals: market.szDecimals)
        let order = try HLAction.order([HLOrder(asset: market.index, isBuy: long, price: entryPx, size: p.sizing.size,
                                                reduceOnly: false, kind: .limit(tif: "Ioc"))])
        let entry: HLReply
        do {
            entry = try await post(order, label: "entry")
        } catch let lost as NoReply {
            // The reply was lost, not necessarily the order: an entry that filled is a position, and it gets its stop as usual.
            // A stop before it went out (the guard, the signer, a Ledger declined) isn't caught here: it comes out as it is.
            // Read a few times: /info may show a fill a moment late. One early read said «no position is open» of an
            // entry that had filled, and it stayed open with no stop and no one told (the 2026-11-18 audit).
            switch await positionAfterLostReply(market.name, until: { $0.map { ($0.size > 0) == long } == true }) {
            case nil:
                throw ExecutionError("The entry's reply didn't come (\(lost.localizedDescription)) and the positions can't be read now. Check \(market.name) on Hyperliquid: if it opened, it has no stop yet.")
            case .some(nil):
                throw ExecutionError("The entry's reply didn't come (\(lost.localizedDescription)), and no \(market.name) position is open after several reads: the money should be on your Hyperliquid balance. "
                    + "The order may still have filled late. Look at «portfolio» before trading \(market.name) again: a \(market.name) position that shows up there is open WITHOUT a stop, and «close \(market.name)» closes it.")
            // prepare refuses a coin with a position, but minutes may have passed since (a bridge, 1Click): one on the
            // other side was opened elsewhere. It isn't this order's fill, and this plan's stop would be one for the wrong side.
            case .some(.some(let open)) where (open.size > 0) != long:
                throw ExecutionError("The entry's reply didn't come (\(lost.localizedDescription)), and what is open on \(market.name) is a \(open.size > 0 ? "long" : "short") of "
                    + "\(Fmt.num(abs(open.size), maxFraction: market.szDecimals)), not the \(long ? "long" : "short") this order opens: no stop was placed for it. "
                    + "If the order filled, it went against that position. Look at «portfolio» before trading \(market.name) again.")
            case .some(.some(let open)):
                report("The entry's reply didn't come, but the \(market.name) position is open: placing its stop.")
                entry = .filled(size: abs(open.size), avgPx: open.entry)
            }
        }
        guard case .filled(let size, let avgPx) = entry else {
            throw ExecutionError("The entry didn't fill (\(entry)). No position, the money is on your Hyperliquid balance.")
        }
        report("\(long ? "Long" : "Short") \(Fmt.num(size, maxFraction: market.szDecimals)) \(market.name) at \(Fmt.price(avgPx)).")

        // Stop and take from the actual fill, so the loss at the stop stays the approved risk.
        let (stop, take) = Self.protectionPrices(entry: avgPx, stopPct: p.intent.stopPct ?? 0, takePct: p.intent.takePct, long: long,
                                                 szDecimals: market.szDecimals)
        try await protect(market, long: long, size: size, stop: stop, take: take)
        var opened = Opened(asset: market.name, size: size, entry: avgPx, stop: stop, take: take)
        if p.intent.partialTake == true { opened.partialTake = await partialTakeAfterEntry(market, long: long, size: size, entry: avgPx, stop: stop) }
        if let pct = p.intent.trailingPct {
            // The position is open and has its stop: a trailing stop that didn't go on is left to the app, not a failed trade.
            do {
                report(try await placeTrailing(market, long: long, size: size, pct: pct))
                opened.trailingOnExchange = true
            } catch let refused as GuardStop { report("The trailing stop wasn't signed (\(refused.localizedDescription)): ihatecrypto moves the stop while it's open.") }
            catch { report("The trailing stop didn't go on (\(error.localizedDescription)): ihatecrypto moves the stop while it's open.") }
        }
        return opened
    }

    /// A market entry's IOC limit: the mark now with the slippage, never past the bound the card showed from its own mark
    /// («no worse than»). The mark may have moved up to 1% since the card, and from the fresh mark alone the limit
    /// reached about 2% from the card's (the 2026-11-18 audit). An entry the tighter limit misses doesn't fill: nothing opens.
    static func entryLimit(card: Decimal, now: Decimal, long: Bool, szDecimals: Int) -> Decimal {
        let far: Decimal = long ? 1 + slippage : 1 - slippage
        return HLAction.price(long ? min(now * far, card * far) : max(now * far, card * far), szDecimals: szDecimals)
    }

    /// The position on `coin` read back after an order's reply didn't come, up to five times (≈ 2.4 s, as placeLimit
    /// reads): /info may show a fill a moment late. `until` ends the wait once the read shows what the order would
    /// leave. `.some(nil)`: read, none open. nil: the positions never read.
    private func positionAfterLostReply(_ coin: String, until seen: (HyperliquidAccount.Position?) -> Bool) async -> HyperliquidAccount.Position?? {
        var last: HyperliquidAccount.Position??
        for attempt in 0..<5 {
            if let positions = try? await HyperliquidAccount.positions(wallet.evm) {
                let open = positions.first { $0.coin == coin && $0.size != 0 }
                last = .some(open)
                if seen(open) { break }
            }
            if attempt < 4 { try? await networkPause(.milliseconds(600)) }
        }
        return last
    }

    /// The entry as one TWAP: started, then the stop and take for the whole position once its first part fills (size 0:
    /// Hyperliquid's position TP/SL grows with it). A TWAP that fills nothing in 90 s, or whose stop doesn't go on, is
    /// stopped: it never builds a position without a stop.
    // The stop is N% from the first part's price. Parts bought higher (lower, for a short) lose more at it: the plan's risk
    // counts parts up to Plan.twapDrift worse, and guardTwap stops a TWAP whose loss at the stop passes 1.5 × that.
    private func runTwap(_ p: Prepared, market: Market, minutes: Int) async throws -> Opened {
        let long = p.intent.side == .long
        let action = try HLAction.twapOrder(asset: market.index, isBuy: long, size: p.sizing.size, minutes: minutes,
                                            randomize: p.intent.twapRandomize == true)
        let id: UInt64
        do {
            let reply = try await post(action, label: "TWAP over \(minutes) min")
            guard case .running(let started) = reply else { throw ExecutionError("Hyperliquid didn't start the TWAP (\(reply)). Nothing was bought.") }
            id = started
        } catch let lost as NoReply {
            // The reply was lost, not necessarily the TWAP: one running on the coin now is this one. Asked a few times:
            // a read that fails isn't «none».
            var found: UInt64?
            for attempt in 0..<5 where found == nil {
                found = (try? await HyperliquidAccount.runningTwaps(wallet.evm, coin: market.name))?.first?.id
                if found == nil, attempt < 4 { try? await networkPause(.seconds(2)) }
            }
            guard let found else {
                throw ExecutionError("The TWAP's reply didn't come (\(lost.localizedDescription)) and Hyperliquid doesn't list it. It may still run with no stop: "
                    + "check \(market.name) on Hyperliquid, «cancel the TWAP» stops it.")
            }
            id = found
        }
        report("TWAP \(id) on Hyperliquid: \(long ? "buying" : "selling") \(Fmt.num(p.sizing.size, maxFraction: market.szDecimals)) \(market.name) over \(TradeIntent.duration(minutes)).")
        func stopTwap() async -> String {
            guard let r = try? await post(HLAction.twapCancel(asset: market.index, id: id), label: "cancel TWAP") else {
                return "The TWAP's cancel got no answer: «cancel the TWAP» stops it."
            }
            return r.isError ? "The TWAP didn't stop (\(r)): «cancel the TWAP» stops it." : "The TWAP is stopped."
        }
        func open() async -> HyperliquidAccount.Position?? {
            (try? await HyperliquidAccount.positions(wallet.evm)).map { $0.first { $0.coin == market.name && $0.size != 0 } }
        }
        // The first part goes at once: the position shows within seconds.
        var first: HyperliquidAccount.Position?
        for attempt in 0..<45 {
            first = await open() ?? nil
            if first != nil || attempt == 44 { break }
            try? await networkPause(.seconds(2))
        }
        guard let first else {
            let stopped = await stopTwap()
            // A part that filled late, or while the positions didn't read, is closed rather than left without a stop.
            switch await open() {
            case .some(nil): throw ExecutionError("The TWAP's first part didn't fill within 90 s. \(stopped) Nothing is open.")
            case .some(.some):
                let closed = (try? await close(asset: market.name)) ?? "The close didn't go through: check \(market.name) on Hyperliquid, it may be open without a stop."
                throw ExecutionError("The TWAP's first part came late. \(stopped) \(closed)")
            case nil: throw ExecutionError("The TWAP's first part didn't show within 90 s and the positions don't read now. \(stopped) Check \(market.name) on Hyperliquid.")
            }
        }
        let (stop, take) = Self.protectionPrices(entry: first.entry, stopPct: p.intent.stopPct ?? 0, takePct: p.intent.takePct, long: long,
                                                 szDecimals: market.szDecimals)
        do {
            func protection(_ size: Decimal) async throws -> HLReply {
                try await post(try Self.protectionAction(asset: market.index, long: long, size: size, stop: stop, take: take, szDecimals: market.szDecimals),
                               label: "stop and take-profit")
            }
            // Size 0 is the whole position as it grows; refused, the whole TWAP's size (reduce-only: no more than what's open).
            var placed = try await protection(0)
            if placed.isError { placed = try await protection(p.sizing.size) }
            if case .error(let e) = placed { throw ExecutionError(e) }
            try await verifyProtection(coin: market.name, stop: stop, take: take)
        } catch {
            let stopped = await stopTwap()
            let closed: String
            do { closed = try await close(asset: market.name) } catch let failed {
                closed = "The close failed too: \(failed.localizedDescription) \(await restoreStop(market, stop: stop))"
            }
            throw ExecutionError("The TWAP's stop didn't go on (\(error.localizedDescription)). \(stopped) \(closed)")
        }
        report("On the exchange: stop \(Fmt.price(stop))\(take.map { " and take-profit \(Fmt.price($0))" } ?? "") for the whole \(market.name) position as the TWAP builds it.")
        var opened = Opened(asset: market.name, size: p.sizing.size, entry: first.entry, stop: stop, take: take)
        opened.twapId = id
        return opened
    }

    /// A trailing stop on the exchange for the whole position, reduce-only. Returns the line for the user.
    private func placeTrailing(_ market: Market, long: Bool, size: Decimal, pct: Decimal) async throws -> String {
        let reply = try await post(try HLAction.trailingStop(asset: market.index, isBuy: !long, size: size, pct: pct), label: "trailing stop \(Fmt.pct(pct))")
        if case .error(let e) = reply { throw ExecutionError(e) }
        return "On the exchange: a trailing stop \(Fmt.pct(pct)) behind the best price. Hyperliquid moves it, with ihatecrypto closed too."
    }

    /// «trail 2%»: a trailing stop on the exchange for the open position, then any earlier one on it cancelled. The fixed
    /// stop stays: whichever is nearer fires first.
    private func trail(asset: String, pct: Decimal) async throws -> String {
        guard pct > 0, pct < 100 else { throw ExecutionError("A trailing stop needs a distance between 0 and 100%.") }
        let market = try await market(asset)
        guard let position = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else {
            return "No open \(asset) position."
        }
        let old = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == asset && ($0.orderType ?? "").contains("Trailing") }
        let line = try await placeTrailing(market, long: position.size > 0, size: abs(position.size), pct: pct)
        if !old.isEmpty { _ = try? await post(HLAction.cancel(old.map { (market.index, $0.oid) }), label: "cancel old trailing stop") }
        report(line)
        return line
    }

    /// Stop and take on an open position as one positionTpsl group, checked among open orders. When they don't go on,
    /// the position is closed so it isn't left unprotected, and when that close fails too, restoreStop puts a stop back.
    private func protect(_ market: Market, long: Bool, size: Decimal, stop: Decimal, take: Decimal?) async throws {
        do {
            let placed = try await post(try Self.protectionAction(asset: market.index, long: long, size: size, stop: stop, take: take,
                                                                  szDecimals: market.szDecimals), label: "stop and take-profit")
            if case .error(let e) = placed { throw ExecutionError(e) }
            try await verifyProtection(coin: market.name, stop: stop, take: take)
        } catch {
            report("The stop didn't go through: \(error.localizedDescription). Closing the position so it isn't left unprotected.")
            let closed: String
            do { closed = try await close(asset: market.name) } catch let failed {
                let left = await restoreStop(market, stop: stop)
                throw ExecutionError("The stop didn't go through and the emergency close failed too: \(failed.localizedDescription) \(left)")
            }
            throw ExecutionError("Position closed: the exchange didn't confirm the stop. \(closed)")
        }
        report("On the exchange: stop \(Fmt.price(stop))\(take.map { " and take-profit \(Fmt.price($0))" } ?? ""). The position is protected.")
    }

    /// After an emergency close that failed, at whatever step: what is still open keeps the stop it has on the exchange
    /// (one that showed up late), or gets `stop`.
    func restoreStop(_ market: Market, stop: Decimal) async -> String {
        guard let positions = try? await HyperliquidAccount.positions(wallet.evm) else {
            return "The positions can't be read now: check \(market.name) on Hyperliquid, it may be open without a stop."
        }
        guard let p = positions.first(where: { $0.coin == market.name && $0.size != 0 }) else { return "No \(market.name) position is open now." }
        let stops = (try? await HyperliquidAccount.openOrders(wallet.evm))?
            .filter { $0.coin == market.name && $0.isTrigger && $0.reduceOnly && ($0.orderType ?? "").contains("Stop") }.compactMap(\.triggerPx) ?? []
        if let on = p.size > 0 ? stops.max() : stops.min() { return "Its stop at \(Fmt.price(on)) is on the exchange." }
        do {
            let placed = try await post(try Self.protectionAction(asset: market.index, long: p.size > 0, size: abs(p.size), stop: stop, take: nil,
                                                                  szDecimals: market.szDecimals), label: "stop back on")
            if case .error(let e) = placed { throw ExecutionError(e) }
            try await verifyProtection(coin: market.name, stop: stop, take: nil)
            return "Its stop at \(Fmt.price(stop)) is back on the exchange now."
        } catch {
            return "It is WITHOUT a stop (\(error.localizedDescription)): set one or close it on Hyperliquid now."
        }
    }

    /// For a limit entry that has filled: half at 1R from the actual entry and stop on the exchange. `.waiting` while the
    /// limit is only partly filled: its stop is still the entry's child, armed on the full fill. A failure throws, so the
    /// guardian can try again; a GuardStop is a declined signature.
    public func addPartialTake(asset: String) async throws -> PartialTake {
        let market = try await market(asset)
        let orders = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == asset }
        guard let p = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else { return .waiting }
        // 1R from the fixed stop: a trailing stop's trigger follows the price.
        guard let stop = orders.first(where: { $0.isTrigger && ($0.orderType ?? "").contains("Stop") && !($0.orderType ?? "").contains("Trailing") })?.triggerPx else {
            if HyperliquidAccount.Order.fillsInPart(orders) { return .waiting }
            throw ExecutionError("\(asset) has no stop on the exchange, so the half has no 1R to go at.")
        }
        return try await placePartialTake(market: market, long: p.size > 0, size: abs(p.size), entry: p.entry, stop: stop, onBook: orders)
            .map(PartialTake.placed) ?? .skipped
    }

    /// The half at 1R right after an entry filled: a failure is said, and the position keeps its stop and take.
    private func partialTakeAfterEntry(_ market: Market, long: Bool, size: Decimal, entry: Decimal, stop: Decimal) async -> Decimal? {
        do { return try await placePartialTake(market: market, long: long, size: size, entry: entry, stop: stop) } catch is NoReply {
            report("Partial take-profit: the exchange's reply didn't come, so it may or may not be on. The stop and full take-profit are in place, look for a take at 1R among Hyperliquid's open orders.")
        } catch {
            report("Partial take-profit didn't go through (\(error.localizedDescription)), the stop and full take-profit are still in place.")
        }
        return nil
    }

    /// Half the position at 1R as a separate reduce-only take; nil when the half is under the $10 minimum. One already on
    /// the book (`onBook`: an earlier try whose reply was lost) counts as placed. Throws when Hyperliquid turns it down.
    private func placePartialTake(market: Market, long: Bool, size: Decimal, entry: Decimal, stop: Decimal,
                                  onBook: [HyperliquidAccount.Order] = []) async throws -> Decimal? {
        let half = HLAction.size(size / 2, szDecimals: market.szDecimals)
        guard half * entry >= 10 else {
            report("Partial take-profit skipped: half the position is below the $10 minimum order.")
            return nil
        }
        let oneR = HLAction.price(entry + (entry - stop), szDecimals: market.szDecimals)
        // ponytail: found by price and size; a stop moved by hand between a lost reply and the next try moves 1R, and a
        // second half goes on (reduce-only, so it can't open anything).
        let placed = "Partial take-profit: \(Fmt.num(half, maxFraction: market.szDecimals)) \(market.name) at 1R → \(Fmt.price(oneR)). After it fills, the stop moves to breakeven."
        if onBook.contains(where: { $0.isTrigger && $0.reduceOnly && $0.triggerPx == oneR && $0.size == half }) {
            report(placed)
            return oneR
        }
        let worst = HLAction.price(oneR * (long ? 1 - Self.triggerSlippage : 1 + Self.triggerSlippage), szDecimals: market.szDecimals)
        let reply = try await post(try HLAction.order([HLOrder(asset: market.index, isBuy: !long, price: worst, size: half, reduceOnly: true,
                                                               kind: .trigger(price: oneR, isMarket: true, tpsl: "tp"))]), label: "partial take-profit")
        guard !reply.isError else { throw ExecutionError("Hyperliquid turned it down: \(reply)") }
        report(placed)
        return oneR
    }

    /// A resting limit entry with its stop and take in one normalTpsl group: the exchange arms them when the
    /// entry fills, so there is no moment with a position and no stop. One that fills at once (the price was already
    /// there) and whose stop the exchange doesn't list gets the stop and take again, and is closed when they don't go on.
    private func placeLimit(_ p: Prepared, market: Market, limit: Decimal) async throws -> Opened {
        let long = p.intent.side == .long
        let through = market.markPx * (long ? Decimal(string: "1.003")! : Decimal(string: "0.997")!)
        let px = HLAction.price(Self.limitFillTest ? through : limit, szDecimals: market.szDecimals)
        let (stop, take) = Self.protectionPrices(entry: px, stopPct: p.intent.stopPct ?? 0, takePct: p.intent.takePct, long: long,
                                                 szDecimals: market.szDecimals)
        let entry = HLOrder(asset: market.index, isBuy: long, price: px, size: p.sizing.size, reduceOnly: false, kind: .limit(tif: "Gtc"))
        let action = try HLAction.order([entry] + Self.protectionOrders(asset: market.index, long: long, size: p.sizing.size, stop: stop, take: take,
                                                                         szDecimals: market.szDecimals), grouping: "normalTpsl")
        let reply = try await post(action, label: "limit with stop and take-profit")
        var filled: (size: Decimal, avgPx: Decimal)?
        if case .filled(let size, let avgPx) = reply { filled = (size, avgPx) }
        // Any status's error wins (HLReply.parse): the entry may have filled, or rest, while its stop or take was turned down.
        let refused: String? = if case .error(let e) = reply { e } else { nil }
        var unconfirmed = refused   // why the group's stop isn't known to be on the exchange
        // Otherwise what's there is read back a few times (≈ 2.4 s): /info may list the limit or show its fill a moment late.
        var read = false, cancelled = false
        var uncancelled: String?   // why an entry left without its stop may still be on the book
        for attempt in 0..<5 where filled == nil {
            if let entry = (try? await HyperliquidAccount.openOrders(wallet.evm))?.first(where: { $0.coin == market.name && !$0.isTrigger && $0.limitPx == px }) {
                guard refused != nil else {
                    report("Limit placed: \(long ? "long" : "short") \(Fmt.num(p.sizing.size, maxFraction: market.szDecimals)) \(market.name) at \(Fmt.price(px)). Stop \(Fmt.price(stop))\(take.map { " and take-profit \(Fmt.price($0))" } ?? ""): active once it fills.")
                    return Opened(asset: market.name, size: p.sizing.size, entry: px, stop: stop, take: take, pending: true)
                }
                // On the book without the stop or take that was turned down: it goes before it fills unprotected. A cancel
                // can go twice, so one whose reply was lost goes once more. A cancel that fails isn't thrown from here: the
                // entry may have filled just before it, and the positions read below decides. Thrown, «it waits on the
                // book» was said of a position open with no stop, and a lost reply was a bare network error (the
                // 2026-11-18 audit and its review).
                for _ in 0..<2 {
                    do {
                        let cancel = try await post(HLAction.cancel([(market.index, entry.oid)]), label: "cancel limit")
                        uncancelled = cancel.isError ? "Hyperliquid didn't cancel it (\(cancel))" : nil
                        break
                    } catch let lost as NoReply {
                        uncancelled = "its cancel got no answer (\(lost.localizedDescription))"
                    } catch {
                        uncancelled = "its cancel wasn't signed (\(error.localizedDescription))"
                        break
                    }
                }
                cancelled = uncancelled == nil
            }
            if let positions = try? await HyperliquidAccount.positions(wallet.evm) {
                read = true
                if let open = positions.first(where: { $0.coin == market.name && $0.size != 0 }) { filled = (abs(open.size), open.entry) }
            }
            if filled == nil, !cancelled, uncancelled == nil, attempt < 4 { try await networkPause(.milliseconds(600)) } else { break }
        }
        // A cancel was tried and no fill shows: one read isn't «none». The entry may have filled just before the cancel
        // (which then answers «already filled»), with /info a moment late: read several times before saying it waits
        // on the book, or that nothing is open (the 2026-11-18 audit's review).
        if filled == nil, cancelled || uncancelled != nil {
            switch await positionAfterLostReply(market.name, until: { $0 != nil }) {
            case .some(.some(let open)): (read, filled) = (true, (abs(open.size), open.entry))
            case .some(nil): read = true
            case nil: break
            }
        }
        guard let filled else {
            guard let refused else { throw ExecutionError("The limit isn't among open orders: \(reply).") }
            if let uncancelled {
                throw ExecutionError("Limit rejected: \(refused). Its entry at \(Fmt.price(px)) may still wait on the book without its stop: \(uncancelled). "
                    + "«cancel the limit» removes it. Until then a fill would be a \(market.name) position WITHOUT a stop."
                    + (read ? "" : " The positions can't be read now either: check \(market.name) on Hyperliquid."))
            }
            // Not seen on the book in these reads isn't «not there»: /info may list it late, and it would fill with no stop.
            throw ExecutionError("Limit rejected: \(refused). " + (cancelled ? "Its entry, waiting on the book without it, was cancelled. No position."
                : read ? "No position, and no \(market.name) limit shows on the book. If one appears there later, it waits WITHOUT its stop: «cancel the limit» removes it."
                : "The positions can't be read now: check \(market.name) on Hyperliquid, it may be open without a stop."))
        }
        // The price was already there: the group armed its stop and take at once.
        if unconfirmed == nil {
            if Self.limitFillTest { unconfirmed = "limitFillTest" } else {
                do { try await verifyProtection(coin: market.name, stop: stop, take: take) } catch { unconfirmed = error.localizedDescription }
            }
        }
        var opened: Opened
        if let why = unconfirmed {
            opened = try await protectFilledLimit(market, long: long, stop: stop, take: take, why: why)
        } else {
            report("The limit filled at once: \(Fmt.num(filled.size, maxFraction: market.szDecimals)) \(market.name) at \(Fmt.price(filled.avgPx)), stop and take-profit are on the exchange.")
            opened = Opened(asset: market.name, size: filled.size, entry: filled.avgPx, stop: stop, take: take)
        }
        // Filled in part, its stop turned down and its entry not cancelled (the cancel failed, or the book never listed
        // the entry to cancel): the rest may still be on the book, past the size the stop above covers.
        if refused != nil, !cancelled, opened.size < p.sizing.size {
            report("The rest of the \(market.name) limit may still wait on the book: \(uncancelled ?? "the book didn't list it to cancel"). "
                + "«cancel the limit» removes it. What it fills later is past the stop's size.")
        }
        // The half at 1R waited for a fill that has happened: it goes on now, as on a market entry.
        if p.intent.partialTake == true {
            opened.partialTake = await partialTakeAfterEntry(market, long: long, size: opened.size, entry: opened.entry, stop: stop)
        }
        return opened
    }

    /// A limit that filled at once without its stop confirmed (`why`): the position read back decides. None open, its stop
    /// or take has closed it already. Open, the stop and take go on it again (protect), at the prices the card showed from
    /// the limit: a fill at once is never worse than the limit, so neither is the loss at the stop.
    private func protectFilledLimit(_ market: Market, long: Bool, stop: Decimal, take: Decimal?, why: String) async throws -> Opened {
        guard let positions = try? await HyperliquidAccount.positions(wallet.evm) else {
            throw ExecutionError("The limit filled at once, its stop isn't confirmed (\(why)) and the positions can't be read now. Check \(market.name) on Hyperliquid: it may be open without a stop.")
        }
        // prepare() refuses a plan on a coin with any position or order: what is open here is this limit.
        guard let open = positions.first(where: { $0.coin == market.name && $0.size != 0 }) else {
            throw ExecutionError("The limit filled at once, and no \(market.name) position is open now: its stop or take-profit has already closed it.")
        }
        report("The limit filled at once, but the exchange didn't confirm its stop (\(why)): placing it again.")
        // ponytail: the group's own stop and take may still show up late; then there are two of each, all reduce-only,
        // and «close» clears them.
        try await protect(market, long: long, size: abs(open.size), stop: stop, take: take)
        return Opened(asset: market.name, size: abs(open.size), entry: open.entry, stop: stop, take: take)
    }

    // MARK: Close

    /// Closes the position at market. Its stop and take stay on the exchange until the position is flat: a close that
    /// doesn't fill (a thin book, a move past 2%), fills in part, loses its reply or isn't signed leaves what is open under
    /// its stop. What could open it again (a limit entry waiting on the book) goes first. Returns a line for the user.
    public func close(asset: String) async throws -> String {
        let market = try await market(asset)
        // A TWAP still buying would open it again: it stops first. A close never waits on that read: it goes on without it,
        // and then keeps the stop and take on the exchange for what the TWAP may still buy.
        var twapUnchecked: String?
        do { _ = try await stopTwaps(market) } catch {
            twapUnchecked = error.localizedDescription
            report("A running TWAP on \(asset) couldn't be checked or stopped (\(error.localizedDescription)): closing anyway.")
        }
        let num = { (d: Decimal) in Fmt.num(d, maxFraction: market.szDecimals) }
        let orders = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == asset }
        let entries = orders.filter { !$0.reduceOnly }
        if !entries.isEmpty {
            let reply = try await post(HLAction.cancel(entries.map { (market.index, $0.oid) }), label: "cancel entries")
            guard !reply.isError else { throw ExecutionError("Hyperliquid didn't cancel the \(asset) limit: \(reply). Nothing was closed.") }
        }
        guard let position = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else {
            let rest = orders.filter { !entries.contains($0) }
            if !rest.isEmpty { _ = try await post(HLAction.cancel(rest.map { (market.index, $0.oid) }), label: "cancel orders") }
            let line = orders.isEmpty ? "No open \(asset) position." : "\(asset) orders cancelled (\(orders.count)), there was no position."
            report(line)
            return line
        }
        let buy = position.size < 0
        let px = HLAction.price(market.markPx * (buy ? 1 + 2 * Self.slippage : 1 - 2 * Self.slippage), szDecimals: market.szDecimals)
        let result: HLReply
        do {
            result = try await post(try HLAction.order([HLOrder(asset: market.index, isBuy: buy, price: px, size: abs(position.size),
                                                                    reduceOnly: true, kind: .limit(tif: "Ioc"))]), label: "close")
        } catch let refused as GuardStop {
            throw refused   // not sent: the position and its stop are as they were
        } catch {
            result = .error(error.localizedDescription)
        }
        // What is open now decides, not the reply: it may be lost, or a stop may have filled first (a reduce-only refusal).
        // A fill of the whole is taken as it is: the positions may not read, or not show it yet.
        let whole = if case .filled(let size, _) = result { size >= abs(position.size) } else { false }
        let after: [HyperliquidAccount.Position]? = whole ? [] : (try? await HyperliquidAccount.positions(wallet.evm))
        let open = after?.first { $0.coin == asset && $0.size != 0 }
        if after == nil || open != nil {
            let stops = orders.filter { $0.isTrigger && $0.reduceOnly && ($0.orderType ?? "").contains("Stop") }.compactMap(\.triggerPx)
            let kept = if let on = buy ? stops.min() : stops.max() {
                "Its stop at \(Fmt.price(on)) stays on the exchange."
            } else {
                "It has no stop on the exchange."
            }
            let what = if let open, abs(open.size) < abs(position.size) {
                "\(num(abs(position.size) - abs(open.size))) of \(num(abs(position.size))) \(asset) closed. \(num(abs(open.size))) is still open."
            } else if open != nil {
                "The \(asset) position is still open."
            } else {
                "The positions can't be read now: check on Hyperliquid whether \(asset) closed."
            }
            throw ExecutionError("The close didn't finish (\(result)). \(what) \(kept)")
        }
        var line = if case .filled(let size, let avgPx) = result {
            "\(asset) position closed: \(num(size)) at \(Fmt.price(avgPx)), PnL before the close \(Fmt.usd(position.unrealizedPnl))."
        } else {
            "\(asset) position is closed (the close order: \(result)): its stop or take-profit may have filled first."
        }
        // Flat now: what is left of its stop and take goes, so a new plan on the asset isn't refused over them.
        if let twapUnchecked {
            line += " A TWAP on \(asset) may still be running (\(twapUnchecked)): its stop and take stay, «cancel the TWAP» stops it."
            report(line)
            return line
        }
        let rest = (try? await HyperliquidAccount.openOrders(wallet.evm))?.filter { $0.coin == asset } ?? orders.filter { !entries.contains($0) }
        if !rest.isEmpty {
            let reply = try? await post(HLAction.cancel(rest.map { (market.index, $0.oid) }), label: "cancel stop and take-profit")
            if reply?.isError != false {
                line += " Its leftover \(asset) orders didn't cancel (\(reply?.description ?? "no answer")): «close \(asset)» again clears them."
            }
        }
        report(line)
        return line
    }

    /// sendAsset to our own address between perp balances — "" is the main one, "xyz" a HIP-3 exchange — then wait
    /// for the credit.
    public func moveMargin(from source: String, to dex: String, usdc: Decimal) async throws {
        func free() async throws -> Decimal {
            dex.isEmpty ? try await Hyperliquid.balance(user: wallet.evm).withdrawable : try await Hyperliquid.dexBalance(user: wallet.evm, dex: dex).withdrawable
        }
        let name = { (d: String) in d.isEmpty ? "the main balance" : d }
        let before = try await free()
        let action = HLSigner.sendAssetAction(destination: wallet.evm, sourceDex: source, destinationDex: dex,
                                              token: "USDC:0x6d1e7cde53ba9467b783cb7c530ce054", amount: try HLAction.number(usdc),
                                              nonce: nonce(), mainnet: true)
        guard case .map(let pairs) = action, case .uint(let n)? = pairs.first(where: { $0.0 == "nonce" })?.1 else { throw ExecutionError("No nonce.") }
        let signature = try await signer.signHyperliquidUser(action, recipients: [])
        try journal.append(.init(chain: "hyperliquid", id: "\(n)", kind: .signed, note: "sendAsset \(name(source)) → \(name(dex)) \(usdc)"))
        let reply = HLReply.parse(try await HLExchange.send(action: action, nonce: n, signature: signature, mainnet: true))
        try journal.append(.init(chain: "hyperliquid", id: "\(n)", kind: reply.isError ? .failed : .confirmed, note: "\(reply)"))
        guard !reply.isError else { throw ExecutionError("Transfer to \(name(dex)) rejected: \(reply).") }
        for _ in 0..<20 {
            if try await free() >= before + usdc * Decimal(string: "0.99")! {
                report("Margin on \(name(dex)): +\(Fmt.num(usdc)) USDC from \(name(source)).")
                return
            }
            try await networkPause(.milliseconds(500))
        }
        throw ExecutionError("Transfer to \(name(dex)) wasn't credited within 10 s.")
    }

    // MARK: Manage

    /// Carries out a command about an open position. Returns a line for the user.
    /// `policy` and `equity`: a stop moved wider than the per-trade rule is refused (nil equity: not checked).
    public func manage(_ command: PositionCommand, asset: String, policy: RiskPolicy = RiskPolicy(), equity: Decimal? = nil) async throws -> String {
        switch command {
        case .cancelOrders: return try await cancelEntries(asset: asset)
        case .close(1): return try await close(asset: asset)
        case .close(let fraction): return try await closePart(asset: asset, fraction: fraction)
        case .stopToBreakeven: return try await moveStop(asset: asset, to: nil, policy: policy, equity: equity)
        case .stopTo(let price): return try await moveStop(asset: asset, to: price, policy: policy, equity: equity)
        case .takeTo(let price): return try await moveTake(asset: asset, to: price)
        case .trail(let pct): return try await trail(asset: asset, pct: pct)
        }
    }

    /// «cancel the limit»: only the entries waiting on the book go. A position, its stop and its take stay as they are.
    private func cancelEntries(asset: String) async throws -> String {
        let market = try await market(asset)
        // A TWAP still building the position is an entry too: it stops by its id, what it bought keeps its stop and take.
        // A TWAP that won't read or stop doesn't keep the limits from going: it's said after them.
        var twaps: [UInt64] = [], twapProblem: String?
        do { twaps = try await stopTwaps(market) } catch { twapProblem = "The \(asset) TWAP couldn't be stopped: \(error.localizedDescription)" }
        let entries = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == asset && !$0.isTrigger && !$0.reduceOnly }
        if entries.isEmpty, !twaps.isEmpty || twapProblem != nil {
            if let twapProblem { throw ExecutionError(twapProblem) }
            let line = "\(asset) TWAP stopped (\(twaps.count)). What it bought stays open with its stop and take-profit."
            report(line)
            return line
        }
        if let twapProblem { report(twapProblem) }
        guard !entries.isEmpty else {
            let line = "No \(asset) limit is waiting on the book, nothing was cancelled."
            report(line)
            return line
        }
        let reply = try await post(HLAction.cancel(entries.map { (market.index, $0.oid) }), label: "cancel limit")
        guard !reply.isError else { throw ExecutionError("Hyperliquid didn't cancel the \(asset) limit: \(reply).") }
        let open = try? await HyperliquidAccount.positions(wallet.evm).contains { $0.coin == asset && $0.size != 0 }
        let line = "\(asset) limit cancelled (\(entries.count))." + (open == true ? " The open position keeps its stop and take-profit." : "")
        report(line)
        return line
    }

    /// What the guardian's look at a TWAP entry came to.
    public enum TwapWatch: Equatable, Sendable {
        /// Running with its stop on the exchange, the loss at it within bounds: nothing to do.
        case running
        /// Hyperliquid runs it no more (finished, or stopped elsewhere): nothing left to watch.
        case ended
        /// Stopped now, and why, for the chat.
        case stopped(String)
    }

    /// The guardian's look at a TWAP entry each pass, read afresh. A stop or take that fired leaves the TWAP buying: it is
    /// stopped first, then what it bought with no stop is closed. A TWAP whose loss at its stop has grown past 1.5 × `risk`
    /// (the plan's: prices moved while it bought) is stopped too. A TWAP that won't stop throws: the next pass tries again,
    /// and the guardian keeps watching it until then.
    public func guardTwap(asset: String, risk: Decimal?) async throws -> TwapWatch {
        let market = try await market(asset)
        let twap = try await HyperliquidAccount.runningTwaps(wallet.evm, coin: asset).first
        let position = try await HyperliquidAccount.positions(wallet.evm).first { $0.coin == asset && $0.size != 0 }
        let stops = try await HyperliquidAccount.openOrders(wallet.evm)
            .filter { $0.coin == asset && $0.isTrigger && $0.reduceOnly && ($0.orderType ?? "").contains("Stop") && !($0.orderType ?? "").contains("Trailing") }
            .compactMap(\.triggerPx)
        if position != nil, stops.isEmpty {
            _ = try await stopTwaps(market)
            return .stopped("The \(asset) TWAP kept buying after its stop: it's stopped. " + (try await close(asset: asset)))
        }
        guard let twap else { return .ended }
        guard let position else {
            _ = try await stopTwaps(market)
            return .stopped("The \(asset) TWAP is stopped: its position's stop or take closed it.")
        }
        let long = position.size > 0
        if let risk, let stop = long ? stops.max() : stops.min() {
            let loss = Self.twapLossAtStop(held: abs(position.size), entry: position.entry, remaining: max(0, twap.size - abs(position.size)),
                                           mark: market.markPx, stop: stop, long: long)
            if loss > risk * Decimal(string: "1.5")! {
                _ = try await stopTwaps(market)
                return .stopped("The \(asset) TWAP is stopped: at its stop it would lose \(Fmt.usd(loss)), more than 1.5 × the plan's \(Fmt.usd(risk)). "
                    + "What it bought keeps its stop and take.")
            }
        }
        return .running
    }

    /// What a TWAP's position loses at `stop`: what it holds from its entry, and what it still buys from the price now.
    public static func twapLossAtStop(held: Decimal, entry: Decimal, remaining: Decimal, mark: Decimal, stop: Decimal, long: Bool) -> Decimal {
        let dir: Decimal = long ? 1 : -1
        return held * max(0, dir * (entry - stop)) + remaining * max(0, dir * (mark - stop))
    }

    /// Every TWAP running on the market, stopped by its id (twapCancel). Returns their ids; one that won't stop throws.
    private func stopTwaps(_ market: Market) async throws -> [UInt64] {
        let ids = try await HyperliquidAccount.runningTwaps(wallet.evm, coin: market.name).map(\.id)
        for id in ids {
            let reply = try await post(HLAction.twapCancel(asset: market.index, id: id), label: "cancel TWAP \(id)")
            // Finished or stopped meanwhile is what was asked.
            if case .error(let e) = reply, !e.contains("never placed, already canceled, or filled") {
                throw ExecutionError("Hyperliquid didn't stop the \(market.name) TWAP: \(e). Nothing else was changed.")
            }
        }
        return ids
    }

    /// New take first, then the old one is cancelled.
    private func moveTake(asset: String, to target: Decimal) async throws -> String {
        let market = try await market(asset)
        guard let position = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else {
            return "No open \(asset) position."
        }
        let long = position.size > 0
        let take = HLAction.price(target, szDecimals: market.szDecimals)
        guard long ? take > market.markPx : take < market.markPx else {
            throw ExecutionError("Take-profit \(Fmt.price(take)) is \(long ? "below" : "above") the current price \(Fmt.price(market.markPx)): it would trigger at once. To exit, type «close».")
        }
        let old = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == asset && $0.isTrigger && ($0.orderType ?? "").contains("Take") }
        func worst(_ p: Decimal) -> Decimal { HLAction.price(p * (long ? 1 - Self.triggerSlippage : 1 + Self.triggerSlippage), szDecimals: market.szDecimals) }
        // A take for the whole position (size 0, as a TWAP's) stays one: a sized one would leave the TWAP's later parts out.
        let size = old.contains { $0.size == 0 } ? 0 : abs(position.size)
        let order = HLOrder(asset: market.index, isBuy: !long, price: worst(take), size: size, reduceOnly: true,
                            kind: .trigger(price: take, isMarket: true, tpsl: "tp"))
        let placed = try await post(try HLAction.order([order], grouping: "positionTpsl"), label: "new take-profit")
        if case .error(let e) = placed { throw ExecutionError("New take-profit rejected: \(e). The old one stays.") }
        let stale = old.filter { $0.triggerPx != take }
        if !stale.isEmpty { _ = try await post(HLAction.cancel(stale.map { (market.index, $0.oid) }), label: "cancel old take-profit") }
        let line = "Take-profit moved to \(Fmt.price(take))."
        report(line)
        return line
    }

    private func closePart(asset: String, fraction: Decimal) async throws -> String {
        let market = try await market(asset)
        guard let position = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else {
            return "No open \(asset) position."
        }
        let size = try Self.partialCloseSize(position: position.size, fraction: fraction, szDecimals: market.szDecimals, asset: asset)
        guard size < abs(position.size) else { return try await close(asset: asset) }   // a share of 1 or more is the whole
        if let why = Self.partialCloseRefusal(position: position.size, fraction: fraction, mark: market.markPx, szDecimals: market.szDecimals, asset: asset) {
            throw ExecutionError(why)
        }
        let buy = position.size < 0
        let px = HLAction.price(market.markPx * (buy ? 1 + 2 * Self.slippage : 1 - 2 * Self.slippage), szDecimals: market.szDecimals)
        let num = { (d: Decimal) in Fmt.num(d, maxFraction: market.szDecimals) }
        let result: HLReply
        do {
            result = try await post(try HLAction.order([HLOrder(asset: market.index, isBuy: buy, price: px, size: size, reduceOnly: true,
                                                                kind: .limit(tif: "Ioc"))]), label: "partial close")
        } catch let lost as NoReply {
            // Sent, the reply lost: what is open now decides, as in close(asset:). Said as «failed», the same words again
            // closed half of what was left (the 2026-11-18 audit).
            let before = abs(position.size)
            let line: String
            switch await positionAfterLostReply(asset, until: { abs($0?.size ?? 0) < before }) {
            case .some(.some(let open)) where abs(open.size) < before:
                line = "Closed \(num(before - abs(open.size))) \(asset) (the reply didn't come, read from the position): \(num(abs(open.size))) left, stop and take-profit in place."
            case .some(nil):
                line = "No \(asset) position is open now (the partial close's reply didn't come): it closed, or its stop or take-profit filled."
            case .some(.some(let open)):
                throw ExecutionError("The partial close's reply didn't come (\(lost.localizedDescription)) and the \(asset) position reads \(num(abs(open.size))) now, no less than before. "
                    + "It may still close: look at «portfolio» before closing more, the same words again would close a share of what is left.")
            case nil:
                throw ExecutionError("The partial close's reply didn't come (\(lost.localizedDescription)) and the positions can't be read now. "
                    + "Part of \(asset) may have closed: look at «portfolio» before closing more.")
            }
            report(line)
            return line
        }
        guard case .filled(let filled, let avgPx) = result else { throw ExecutionError("The partial close didn't fill: \(result).") }
        let left = abs(position.size) - filled
        let line = "Closed \(num(filled)) \(asset) at \(Fmt.price(avgPx)). \(num(left)) left, stop and take-profit in place."
        report(line)
        return line
    }

    /// New stop first, then the old one is cancelled: the position is never without a stop.
    /// `to: nil` = breakeven: the entry plus both taker fees, so a stop-out costs nothing.
    private func moveStop(asset: String, to target: Decimal?, policy: RiskPolicy, equity: Decimal?) async throws -> String {
        let market = try await market(asset)
        guard let position = try await HyperliquidAccount.positions(wallet.evm).first(where: { $0.coin == asset && $0.size != 0 }) else {
            return "No open \(asset) position."
        }
        let long = position.size > 0
        if Self.stopMoveFailTest > 0 { Self.stopMoveFailTest -= 1; throw ExecutionError("stopMoveFailTest: nothing sent.") }
        let stop = HLAction.price(target ?? Guardian.breakeven(entry: position.entry, long: long), szDecimals: market.szDecimals)
        guard long ? stop < market.markPx : stop > market.markPx else {
            throw ExecutionError("Stop \(Fmt.price(stop)) is \(long ? "above" : "below") the current price \(Fmt.price(market.markPx)): it would trigger at once. To exit, type «close».")
        }
        // A trailing stop on the exchange («Trailing Stop Market») isn't this stop: it stays and moves by itself.
        let old = try await HyperliquidAccount.openOrders(wallet.evm).filter {
            $0.coin == asset && $0.isTrigger && ($0.orderType ?? "").contains("Stop") && !($0.orderType ?? "").contains("Trailing")
        }
        let current = long ? old.compactMap(\.triggerPx).max() : old.compactMap(\.triggerPx).min()
        // A TWAP still buying puts the stop on the whole position it builds: the rule counts what it holds at its entry and
        // what it still buys at the price now.
        let held = abs(position.size)
        let rest = max(0, ((try await HyperliquidAccount.runningTwaps(wallet.evm, coin: asset)).first?.size ?? 0) - held)
        let entry = (held * position.entry + rest * market.markPx) / (held + rest)
        if let loss = Self.stopBreaksRule(long: long, entry: entry, size: held + rest, stop: stop, current: current, equity: equity, policy: policy),
           let equity {
            throw ExecutionError("A stop at \(Fmt.price(stop)) means −\(Fmt.usd(loss)), \(Fmt.pct((loss / equity * 100).rounded(1, .plain))) of capital. The rule: at most \(Fmt.pct(policy.maxRiskPct)). Stop not moved.")
        }
        // A stop for the whole position (size 0, as a TWAP's) stays one: a sized one would leave the TWAP's later parts out.
        let size = old.contains { $0.size == 0 } ? 0 : abs(position.size)
        let orders = Self.protectionOrders(asset: market.index, long: long, size: size, stop: stop, take: nil, szDecimals: market.szDecimals)
        let placed = try await post(try HLAction.order(orders, grouping: "positionTpsl"), label: "new stop")
        if case .error(let e) = placed { throw ExecutionError("New stop rejected: \(e). The old one stays.") }
        try await verifyProtection(coin: asset, stop: stop, take: nil)
        let stale = old.filter { $0.triggerPx != stop }
        if !stale.isEmpty { _ = try await post(HLAction.cancel(stale.map { (market.index, $0.oid) }), label: "cancel old stop") }
        // A TWAP still buying builds the position past this stop's breakeven: «can no longer end in a loss» was false for
        // the parts it buys above it (the 2026-11-18 audit).
        let line = target != nil ? "Stop moved to \(Fmt.price(stop))."
            : rest > 0 ? "Stop at breakeven for the \(Fmt.num(held, maxFraction: market.szDecimals)) \(asset) held so far: \(Fmt.price(stop)) (entry \(Fmt.price(position.entry)) plus fees). "
                + "The TWAP is still \(long ? "buying" : "selling"): what it \(long ? "buys above" : "sells below") that price loses at this stop. «cancel the TWAP» ends it."
            : "Stop at breakeven: \(Fmt.price(stop)) (entry \(Fmt.price(position.entry)) plus fees). The trade can no longer end in a loss, barring slippage."
        report(line)
        return line
    }

    /// The loss at a new stop when it is wider than the per-trade rule allows; nil when it's within the rule, when it
    /// tightens the current stop (or there is none), or when the capital is unknown — the same rule as «stop N%».
    static func stopBreaksRule(long: Bool, entry: Decimal, size: Decimal, stop: Decimal, current: Decimal?, equity: Decimal?,
                               policy: RiskPolicy) -> Decimal? {
        if let current, long ? stop >= current : stop <= current { return nil }
        guard current != nil, let equity, equity > 0 else { return nil }
        let loss = max(0, long ? entry - stop : stop - entry) * size + size * (entry + stop) * RiskCalc.tradeFee
        // «Ask me» and «Just warn» let a wider stop through: the chat's card says the loss before Confirm.
        return policy.limitMode == .block && loss / equity * 100 > policy.maxRiskPct ? loss : nil
    }

    /// The size a partial close sends: the share in whole steps of the market's szDecimals, rounded down. A share smaller
    /// than one step is refused: it used to fall through to close(asset:), which closed the whole position and its stop.
    /// Hyperliquid's $10 minimum order counts for a reduce-only close too: a part worth less is refused by the venue (seen
    /// on mainnet: a 0.003 ETH close, $8, refused while the whole 0.004, $10.6, went). Said before anything is sent, with
    /// the way that works; nil when the part reaches $10 or is the whole position.
    public static func partialCloseRefusal(position: Decimal, fraction: Decimal, mark: Decimal, szDecimals: Int, asset: String) -> String? {
        guard fraction < 1, mark > 0, let size = try? partialCloseSize(position: position, fraction: fraction, szDecimals: szDecimals, asset: asset),
              size < abs(position) else { return nil }
        let part = size * mark
        guard part < Plan.minNotional else { return nil }
        let name = asset.hasPrefix("xyz:") ? String(asset.dropFirst(4)) : asset
        return "Closing \(Fmt.pct(fraction * 100)) of the \(name) position is \(Fmt.usd(part)), under Hyperliquid's $10 minimum order, which counts for a close too. "
            + "Nothing was closed: the stop and take-profit stay. Close it all (\(Fmt.usd(abs(position) * mark))), or a share worth $10 or more."
    }

    static func partialCloseSize(position: Decimal, fraction: Decimal, szDecimals: Int, asset: String) throws -> Decimal {
        // A third is 0.333…3: a third of 3 steps came to 0.99…9 steps and rounded down to none.
        var exact = abs(position) * fraction, wanted = Decimal()
        NSDecimalRound(&wanted, &exact, 20, .plain)
        let size = HLAction.size(wanted, szDecimals: szDecimals)
        guard size > 0 else {
            let step = 1 / pow(Decimal(10), szDecimals)
            throw ExecutionError("Closing \(Fmt.pct(fraction * 100)) of \(Fmt.num(abs(position), maxFraction: szDecimals)) \(asset) is "
                + "\(Fmt.num(wanted, maxFraction: max(6, szDecimals + 3))) \(asset), less than the smallest step, \(Fmt.num(step, maxFraction: szDecimals)) \(asset). "
                + "Nothing was closed, the stop and take-profit stay. Close a bigger share, or type «close» for the whole position.")
        }
        return size
    }

    private func market(_ asset: String) async throws -> Market {
        guard let m = try await Hyperliquid.markets()[asset], m.index >= 0 else { throw ExecutionError("No \(asset) market.") }
        return m
    }

    // MARK: Hyperliquid

    func nonce() -> UInt64 {
        lastNonce = max(UInt64(Date().timeIntervalSince1970 * 1000), lastNonce + 1)
        return lastNonce
    }

    /// Signs, journals before sending, sends, journals the reply. An order carries ihatecrypto's fee once the account has
    /// approved it; a refusal over the fee (the approval taken back meanwhile) never stops an order: it goes again without.
    func post(_ action: MsgPack, label: String) async throws -> HLReply {
        if HLAction.type(action) == "order", (await allowedFee() ?? 0) >= HLBuilder.fee {
            let reply = try await send(HLAction.withBuilder(action), label: label)
            guard case .error(let e) = reply, e.lowercased().contains("builder") else { return reply }
            allowed = 0
        }
        return try await send(action, label: label)
    }

    /// Signed and journaled, then no answer: the action may be on the exchange. Everything `send` throws after the
    /// `.signed` line is one, so a caller tells «may have gone» from a stop before it went out. Says what the cause says.
    struct NoReply: LocalizedError {
        let error: any Error
        var errorDescription: String? { error.localizedDescription }
    }

    private func send(_ action: MsgPack, label: String) async throws -> HLReply {
        let nonce = nonce()
        let signature = try await signer.signHyperliquid(action, nonce: nonce)
        try journal.append(.init(chain: "hyperliquid", id: "\(nonce)", kind: .signed, note: label))
        do {
            let reply = HLReply.parse(try await HLExchange.send(action: action, nonce: nonce, signature: signature, mainnet: true))
            try journal.append(.init(chain: "hyperliquid", id: "\(nonce)", kind: reply.isError ? .failed : .confirmed, note: "\(reply)"))
            return reply
        } catch { throw NoReply(error: error) }
    }

    // MARK: ihatecrypto's fee and referral code (HLBuilder)

    /// What this account lets ihatecrypto take, in tenths of a basis point; nil when Hyperliquid didn't answer.
    public static func allowedFee(_ user: String) async -> UInt64? {
        (try? await hlInfo(["type": "maxBuilderFee", "user": user.lowercased(), "builder": HLBuilder.address]) as? NSNumber)?.uint64Value
    }

    func allowedFee() async -> UInt64? {
        if !allowedRead { (allowed, allowedRead) = (await Self.allowedFee(wallet.evm), true) }
        return allowed
    }

    /// Before the first order of a move the user confirmed: ihatecrypto's fee approved once (the signer shows it; turned
    /// down, the move stops before any order), and the referral code bound when the account has none. A fee Hyperliquid
    /// won't take, or a signer that can't sign it, leaves the trade without the fee.
    func prepareFee() async throws {
        if askFee, let fee = await allowedFee(), fee < HLBuilder.fee {
            do { try await setFeeApproval(true) } catch let stop as GuardStop { throw stop } catch {}
        }
        await bindReferral()
    }

    /// Approves ihatecrypto's fee (`HLBuilder.rate`) for this account, or takes the approval back (`on` false).
    public func setFeeApproval(_ on: Bool) async throws {
        let n = nonce()
        let action = HLBuilder.approveAction(maxFeeRate: on ? HLBuilder.rate : HLBuilder.revoke, nonce: n, mainnet: true)
        let note = on ? "approve ihatecrypto's fee \(HLBuilder.rate)" : "take back ihatecrypto's fee"
        let signature = try await signer.signHyperliquidUser(action, recipients: [])
        try journal.append(.init(chain: "hyperliquid", id: "\(n)", kind: .signed, note: note))
        let reply = HLReply.parse(try await HLExchange.send(action: action, nonce: n, signature: signature, mainnet: true))
        try journal.append(.init(chain: "hyperliquid", id: "\(n)", kind: reply.isError ? .failed : .confirmed, note: "\(note): \(reply)"))
        guard !reply.isError else { throw ExecutionError("Hyperliquid didn't take it: \(reply).") }
        (allowed, allowedRead) = (on ? HLBuilder.fee : 0, true)
        if on { report("ihatecrypto's fee approved: \(HLBuilder.rate) of each Hyperliquid trade, on top of the exchange's own.") }
    }

    /// Binds ihatecrypto's referral code to an account that has none (4% off its Hyperliquid fees), signed like an order:
    /// by the trading key, without a prompt. Once per account per run of the app; nothing in it stops a trade.
    func bindReferral() async {
        let user = wallet.evm.lowercased()
        guard Self.referralLooked.withLock({ $0.insert(user).inserted }),
              let state = try? await Self.hlInfo(["type": "referral", "user": user]) as? [String: Any], state["referredBy"] is NSNull,
              let reply = try? await post(HLBuilder.referrerAction, label: "referral code \(HLBuilder.referralCode)"), !reply.isError else { return }
        report("Referral code \(HLBuilder.referralCode) on: 4% off your Hyperliquid fees.")
    }

    private func verifyProtection(coin: String, stop: Decimal, take: Decimal?) async throws {
        // The exchange lists new trigger orders within a moment; ask a few times.
        for attempt in 0..<5 {
            let triggers = try await HyperliquidAccount.openOrders(wallet.evm).filter { $0.coin == coin && $0.isTrigger }
            let prices = Set(triggers.compactMap(\.triggerPx))
            if prices.contains(stop), take.map(prices.contains) ?? true { return }
            if attempt < 4 { try await networkPause(.milliseconds(600)) }
        }
        throw ExecutionError("the stop isn't among open orders")
    }

    /// Sends a signed Solana transaction already journaled as signed, and waits for its outcome. A node that refuses it at
    /// preflight (its simulation failed: the route moved since the check) hasn't sent it — unless an earlier node in the
    /// retry chain had — so it's waited out to its last valid block like any other: one that never lands is «expired», a
    /// move that failed with nothing sent, never one of unknown outcome that the chat won't let the user retry.
    func broadcastSolana(_ signed: Data, signature: String, lastValid: UInt64) async throws -> SolanaRPC.Outcome {
        do { _ = try await rpc.send(signed) } catch let e as WalletError where e.message.contains("simulation failed") {
            report("Solana refused the transaction at its check before sending (the route moved): making sure it didn't land.")
        }
        return try await rpc.waitForConfirmation(signature, lastValidBlockHeight: lastValid)
    }

    static func leverageAction(asset: Int, leverage: Int) -> MsgPack {
        .map([("type", .string("updateLeverage")), ("asset", .uint(UInt64(asset))), ("isCross", .bool(false)), ("leverage", .uint(UInt64(leverage)))])
    }

    static func protectionPrices(entry: Decimal, stopPct: Decimal, takePct: Decimal?, long: Bool, szDecimals: Int) -> (stop: Decimal, take: Decimal?) {
        let dir: Decimal = long ? 1 : -1
        let stop = HLAction.price(entry * (1 - dir * stopPct / 100), szDecimals: szDecimals)
        let take = takePct.map { HLAction.price(entry * (1 + dir * $0 / 100), szDecimals: szDecimals) }
        return (stop, take)
    }

    /// Stop and take as one positionTpsl group: reduce-only market triggers on the opposite side.
    static func protectionAction(asset: Int, long: Bool, size: Decimal, stop: Decimal, take: Decimal?, szDecimals: Int) throws -> MsgPack {
        try HLAction.order(protectionOrders(asset: asset, long: long, size: size, stop: stop, take: take, szDecimals: szDecimals), grouping: "positionTpsl")
    }

    static func protectionOrders(asset: Int, long: Bool, size: Decimal, stop: Decimal, take: Decimal?, szDecimals: Int) -> [HLOrder] {
        func worst(_ trigger: Decimal) -> Decimal {
            HLAction.price(trigger * (long ? 1 - triggerSlippage : 1 + triggerSlippage), szDecimals: szDecimals)
        }
        var orders = [HLOrder(asset: asset, isBuy: !long, price: worst(stop), size: size, reduceOnly: true,
                              kind: .trigger(price: stop, isMarket: true, tpsl: "sl"))]
        if let take {
            orders.append(HLOrder(asset: asset, isBuy: !long, price: worst(take), size: size, reduceOnly: true,
                                  kind: .trigger(price: take, isMarket: true, tpsl: "tp")))
        }
        return orders
    }

    // MARK: Bridge (Relay, Solana USDC → Hyperliquid perp or USDC on an EVM chain)

    /// The bridge transaction and the balance lines its simulation gives. `decimals` are the destination's;
    /// `topupGasUSD` adds that much native coin for gas on an EVM destination.
    /// `swap`: the destination is another token (Relay swaps on the way), so the cost is judged by USD in against USD out.
    /// Relay's quote for a move that's about to run, its order handed to the signer: a deposit naming that order signs only
    /// once the signer has checked whom it pays (Relay.Quote.order, SignerRequest.relayOrder).
    func relayQuote(user: String, recipient: String, originChain: UInt64, destinationChain: UInt64, originCurrency: String,
                    destinationCurrency: String, amount: UInt64, exactOutput: Bool = false, topupGasUSD: Decimal? = nil, units: String? = nil,
                    usePermit: Bool = false, useDepositAddress: Bool = false, refundTo: String? = nil) async throws -> Relay.Quote {
        let quote = try await Relay.quote(user: user, recipient: recipient, originChain: originChain, destinationChain: destinationChain,
                                          originCurrency: originCurrency, destinationCurrency: destinationCurrency, amount: amount,
                                          exactOutput: exactOutput, topupGasUSD: topupGasUSD, units: units, usePermit: usePermit,
                                          useDepositAddress: useDepositAddress, refundTo: refundTo)
        if let order = quote.order { try await signer.registerRelayOrder(order) }
        return quote
    }

    func prepareBridge(_ amount: Bridge.Amount, to chain: UInt64 = Relay.Chain.hyperliquid, currency: String = Relay.Currency.hyperliquidUSDC,
                       decimals: Int = 8, topupGasUSD: Decimal? = nil, swap: Bool = false) async throws -> (step: BridgeStep, changes: [String]) {
        let usdcMint = Relay.Currency.solanaUSDC
        let (units, exactOutput): (UInt64, Bool) = switch amount {
        case .arrive(let v): (NSDecimalNumber(decimal: (v * Decimal(sign: .plus, exponent: decimals, significand: 1)).rounded(0, .up)).uint64Value, true)
        case .send(let v): (v.sixDecimalUnits, false)
        }
        let quote = try await relayQuote(user: wallet.solana, recipient: wallet.evm, originChain: Relay.Chain.solana,
                                          destinationChain: chain, originCurrency: usdcMint,
                                          destinationCurrency: currency, amount: units, exactOutput: exactOutput, topupGasUSD: topupGasUSD)
        let binding = BindingGuard.check(["sender": quote.sender, "recipient": quote.recipient],
                                         expected: ["sender": wallet.solana, "recipient": wallet.evm], subject: "Relay quote")
        guard binding.ok else { throw GuardStop(binding.problems.joined(separator: " ")) }
        guard let spendUnits = UInt64(quote.amountIn), spendUnits > 0 else { throw ExecutionError("Relay didn't give the amount to send.") }
        let spend = Decimal(spendUnits) / 1_000_000
        let arriving = Decimal(string: quote.amountOutFormatted) ?? 0
        // Hyperliquid charges once for opening an account and Relay passes it on as its gas. It's allowed on top of the
        // cap only while Hyperliquid says the account doesn't exist, and only up to $1.50 (measured 2026-09-28: $1.20).
        var opening: Decimal = 0
        if chain == Relay.Chain.hyperliquid, (try? await Hyperliquid.isNewAccount(wallet.evm)) == true {
            opening = min(Decimal(string: quote.relayerGasUSD) ?? 0, Decimal(string: "1.5")!)
        }
        // Bridge costs are capped: over what arrives (and the gas asked for) at most 3%, never more than $1; small bridges
        // may cost up to $0.15, Relay's floor for delivering gas (measured 2026-09-26: ≈ $0.10 on a $2 bridge to Base).
        let worth = swap ? Decimal(string: quote.amountOutUSD) ?? 0 : arriving
        try Self.checkLoss(spend - worth - (topupGasUSD ?? 0) - opening, paid: spend,
                           cap: min(max(worth * Decimal(string: "0.03")!, Decimal(string: "0.15")!), 1), what: swap ? "Relay's swap" : "Relay")
        let have = try await rpc.tokenBalance(owner: wallet.solana, mint: usdcMint)
        guard have >= spendUnits else { throw ExecutionError("\(Fmt.num(Decimal(have) / 1_000_000)) USDC on Solana, the bridge needs \(Fmt.num(spend)).") }

        let (blockhash, lastValid) = try await rpc.latestBlockhash()
        let unsigned = SolanaTransaction.unsigned(try SolanaTransaction.compileMessage(quote.solanaInstructions, payer: wallet.solana, blockhash: blockhash))
        let message = try SolanaMessage.parse(transaction: unsigned)
        let myUSDC = try SPL.associatedAccount(owner: wallet.solana, mint: usdcMint)
        let owners = [myUSDC: wallet.solana]
        // Checked here for a readable reason and for the preview; the signer checks again on its own.
        var verdict = SolanaGuard.check(message, accounts: message.staticKeys, policy: SolanaPolicy(owner: wallet.solana), tokenOwners: owners)
        let solBefore = try await rpc.balance(wallet.solana)
        let simulation = try await rpc.simulate(unsigned, watch: [myUSDC, wallet.solana], sigVerify: false)
        // A failed simulation says nothing about balances: stop here rather than quote made-up changes.
        if let error = simulation.error { throw ExecutionError("The simulation failed, so nothing was signed: \(error)") }
        let usdcAfter = simulation.after[myUSDC]?.token ?? 0
        let solAfter = simulation.after[wallet.solana]?.lamports ?? 0
        verdict.merge(SolanaGuard.balances([
            .init(label: "USDC", before: Int64(have), after: Int64(usdcAfter), atLeast: -Int64(spendUnits)),
            .init(label: "lamports", before: Int64(solBefore), after: Int64(solAfter), atLeast: -5_000_000),
        ]))
        guard verdict.ok else { throw GuardStop("The guard stopped the bridge: " + verdict.problems.joined(separator: " ")) }
        func usdc(_ u: UInt64) -> String { Fmt.num(Decimal(u) / 1_000_000, maxFraction: 6) }
        func sol(_ l: UInt64) -> String { Fmt.num(Decimal(l) / 1_000_000_000, maxFraction: 6) }
        var changes = [
            "Solana USDC: \(usdc(have)) → \(usdc(usdcAfter)) (−\(usdc(have - min(have, usdcAfter)))), simulated.",
            "Solana SOL: \(sol(solBefore)) → \(sol(solAfter)) (network fee), simulated.",
        ]
        if let gas = Decimal(string: quote.gasTopup), gas > 0 {
            let coin = EVMNetwork.all.first { $0.relayChain == chain }?.gasCoin ?? "ETH"
            changes.append("Gas for the destination: +\(Fmt.num(gas, maxFraction: 6)) \(coin) arrives with the USDC.")
        }
        // Held at the signer to the deposit checked here: this much of Solana's USDC, for an order paying this wallet.
        let there = EVMNetwork.all.first { $0.relayChain == chain }?.name ?? "Hyperliquid"
        let cap = SignerCap(asset: usdcMint, units: spendUnits, payee: wallet.evm, card: "\(usdc(spendUnits)) USDC to \(there)")
        return (BridgeStep(requestId: quote.requestId, unsigned: unsigned, accounts: message.staticKeys, tokenOwners: owners,
                           lastValid: lastValid, spend: spend, arriving: arriving, feesUSD: quote.feesUSD, chain: chain, opening: opening, cap: cap), changes)
    }

    /// Returns the Solana transaction's signature.
    @discardableResult
    func sendBridge(_ b: BridgeStep) async throws -> String {
        let signed = try await SignerCap.$current.withValue(b.cap) {
            try await signer.signSolana(b.unsigned, accounts: b.accounts, recipients: [], tokenOwners: b.tokenOwners)
        }
        guard signed.count == b.unsigned.count, signed.subdata(in: 65..<signed.count) == b.unsigned.subdata(in: 65..<b.unsigned.count) else {
            throw GuardStop("What was signed isn't what was checked.")
        }
        let signature = Base58.encode(signed.subdata(in: 1..<65))
        let toHyperliquid = b.chain == Relay.Chain.hyperliquid
        let hlBefore = toHyperliquid ? try await Hyperliquid.balance(user: wallet.evm).withdrawable : 0
        try journal.append(.init(chain: "relay", id: b.requestId, kind: .signed, note: "\(b.note ?? "Solana USDC→\(toHyperliquid ? "Hyperliquid" : EVMNetwork.all.first { $0.relayChain == b.chain }?.name ?? "chain \(b.chain)")"), tx \(signature)"))
        try journal.append(.init(chain: "solana", id: signature, kind: .signed, note: "Relay deposit \(b.requestId); valid until block \(b.lastValid)"))
        let started = Date()
        switch try await broadcastSolana(signed, signature: signature, lastValid: b.lastValid) {
        case .confirmed: try journal.append(.init(chain: "solana", id: signature, kind: .confirmed))
        // Relay's order ends with its deposit: left «signed», the app would take the move for one still on its way.
        case .failed(let e):
            try journal.append(.init(chain: "solana", id: signature, kind: .failed, note: e))
            try journal.append(.init(chain: "relay", id: b.requestId, kind: .failed, note: "its Solana deposit failed"))
            throw ExecutionError("The bridge transaction failed: \(e). The money stayed on Solana.")
        case .expired:
            try journal.append(.init(chain: "solana", id: signature, kind: .expired))
            try journal.append(.init(chain: "relay", id: b.requestId, kind: .expired))
            throw ExecutionError("The bridge transaction didn't make it into a block. The money stayed on Solana, you can retry.")
        }
        while Date().timeIntervalSince(started) < 180 {
            let status = try await Relay.status(requestId: b.requestId).status
            if status == "success" {
                try journal.append(.init(chain: "relay", id: b.requestId, kind: .settled, note: status))
                break
            }
            if ["refund", "failure"].contains(status) {
                try journal.append(.init(chain: "relay", id: b.requestId, kind: .failed, note: status))
                throw ExecutionError("Relay returned \(status). Check your Solana balance.")
            }
            try await networkPause(.seconds(1))
        }
        // An EVM destination: the caller waits for the tokens on its own chain.
        guard toHyperliquid else { return signature }
        // Wait for the credit itself: the trade needs it on the balance, not just in Relay's status.
        let target = hlBefore + b.arriving * Decimal(string: "0.99")!
        while Date().timeIntervalSince(started) < 240 {
            if try await Hyperliquid.balance(user: wallet.evm).withdrawable >= target {
                report("Bridge done in \(Int(Date().timeIntervalSince(started))) s: \(Fmt.num(b.arriving)) USDC on Hyperliquid. \(Explorer.solanaTx(signature))")
                return signature
            }
            try await networkPause(.seconds(1))
        }
        throw ExecutionError("Relay didn't credit the USDC within 4 minutes. Order \(b.requestId) is in the journal, the trade wasn't opened.")
    }
}

// MARK: - Replies and account state

/// What /exchange answered for one action (the first order status for order actions).
public enum HLReply: Equatable, Sendable, CustomStringConvertible {
    case ok
    case filled(size: Decimal, avgPx: Decimal)
    case resting
    /// A TWAP the exchange runs now, by its id.
    case running(twapId: UInt64)
    case error(String)

    public var isError: Bool { if case .error = self { true } else { false } }

    public var description: String {
        switch self {
        case .ok: "ok"
        case .filled(let s, let p): "filled \(s) at \(p)"
        case .resting: "resting on the book"
        case .running(let id): "TWAP \(id) running"
        case .error(let e): e
        }
    }

    public static func parse(_ data: Data) -> HLReply {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .error(String(decoding: data.prefix(200), as: UTF8.self))
        }
        guard j["status"] as? String == "ok" else { return .error("\(j["response"] ?? j)") }
        let data = (j["response"] as? [String: Any])?["data"] as? [String: Any]
        // One status, not a list: a TWAP's or a trailing stop's.
        if let e = (data?["status"] as? [String: Any])?["error"] as? String { return .error(e) }
        if let id = (((data?["status"] as? [String: Any])?["running"] as? [String: Any])?["twapId"] as? NSNumber)?.uint64Value {
            return .running(twapId: id)
        }
        let statuses = data?["statuses"] as? [Any] ?? []
        // Several statuses (stop and take): any error wins, otherwise the first one describes the action.
        for case let s as [String: Any] in statuses {
            if let e = s["error"] as? String { return .error(e) }
        }
        guard let first = statuses.first else { return .ok }
        if let f = (first as? [String: Any])?["filled"] as? [String: Any],
           let size = (f["totalSz"] as? String).flatMap({ Decimal(string: $0) }), let px = (f["avgPx"] as? String).flatMap({ Decimal(string: $0) }) {
            return .filled(size: size, avgPx: px)
        }
        if (first as? [String: Any])?["resting"] != nil { return .resting }
        return .ok
    }
}

public enum HyperliquidAccount {
    public struct Order: Decodable, Sendable, Equatable {
        public let coin: String
        public let oid: UInt64
        public let isTrigger: Bool
        public let triggerPx: Decimal?
        public let limitPx: Decimal?
        public let size: Decimal?
        /// "B" buy, "A" sell.
        public let side: String?
        /// "Limit", "Stop Market", "Take Profit Market"…
        public let orderType: String?
        /// Only shrinks a position (a stop, a take, a close), never opens one.
        public let reduceOnly: Bool
        /// A resting entry's own stop and take (normalTpsl): armed when it fills.
        public let children: [Order]

        /// One coin's open orders while its limit is only partly filled: the rest waits on the book, and the stop with
        /// it as a child, armed on the full fill (Hyperliquid's normalTpsl).
        public static func fillsInPart(_ orders: [Order]) -> Bool {
            orders.contains { !$0.isTrigger && !$0.reduceOnly } && !orders.contains { $0.isTrigger && ($0.orderType ?? "").contains("Stop") }
        }

        enum CodingKeys: String, CodingKey { case coin, oid, isTrigger, triggerPx, limitPx, sz, side, orderType, reduceOnly, children }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            coin = try c.decode(String.self, forKey: .coin)
            oid = try c.decode(UInt64.self, forKey: .oid)
            isTrigger = try c.decodeIfPresent(Bool.self, forKey: .isTrigger) ?? false
            triggerPx = try c.decodeIfPresent(String.self, forKey: .triggerPx).flatMap { Decimal(string: $0) }
            limitPx = try c.decodeIfPresent(String.self, forKey: .limitPx).flatMap { Decimal(string: $0) }
            size = try c.decodeIfPresent(String.self, forKey: .sz).flatMap { Decimal(string: $0) }
            side = try c.decodeIfPresent(String.self, forKey: .side)
            orderType = try c.decodeIfPresent(String.self, forKey: .orderType)
            reduceOnly = try c.decodeIfPresent(Bool.self, forKey: .reduceOnly) ?? false
            // Read for the risk sum only: a child in an unexpected shape must not hide the open orders.
            children = (try? c.decodeIfPresent([Order].self, forKey: .children)) ?? []
        }
    }

    public struct Position: Sendable, Equatable {
        public let coin: String
        /// Signed: negative for a short.
        public let size: Decimal
        public let entry: Decimal
        public let unrealizedPnl: Decimal
        public let liquidation: Decimal?
    }

    /// What the open positions and the resting limit entries lose if every stop fills; nil when one of them has no stop.
    /// `spot`: coins the wallet holds by market (Hedge.spot): a short of them loses at its stop what they gain, so only the
    /// part of a short beyond them counts.
    public static func riskAtStops(positions: [Position], orders: [Order], spot: [String: Decimal] = [:]) -> Decimal? {
        func stops(_ coin: String, _ own: [Order] = []) -> [Decimal] {
            (own + orders.filter { $0.coin == coin }).filter { $0.isTrigger && ($0.orderType ?? "").contains("Stop") }.compactMap(\.triggerPx)
        }
        var total: Decimal = 0
        for p in positions where p.size != 0 {
            // The stop that fills first is the one nearest the entry on the losing side.
            guard let stop = p.size > 0 ? stops(p.coin).max() : stops(p.coin).min() else { return nil }
            let covered = p.size < 0 ? min(abs(p.size), spot[p.coin] ?? 0) : 0
            total += max(0, (p.size > 0 ? p.entry - stop : stop - p.entry) * (abs(p.size) - covered))
        }
        // A limit entry still waiting loses as much once it fills: at its own stop (armed with it) or the coin's.
        for o in orders where !o.isTrigger && !o.reduceOnly {
            guard let px = o.limitPx, let size = o.size, size > 0 else { continue }
            let buy = o.side == "B"
            guard let stop = buy ? stops(o.coin, o.children).max() : stops(o.coin, o.children).min() else { return nil }
            total += max(0, (buy ? px - stop : stop - px) * size)
        }
        return total
    }

    /// What the parts running TWAPs haven't bought yet lose at their coin's stop, bought at today's price: the open
    /// positions count what they hold, this the rest. nil when a TWAP's coin has no stop or no price.
    // ponytail: the part not bought yet is the TWAP's size less the position on its coin; a position from before it hides part of it.
    public static func twapRisk(_ twaps: [Twap], positions: [Position], orders: [Order], marks: [String: Decimal]) -> Decimal? {
        var total: Decimal = 0
        for t in twaps {
            let held = abs(positions.first { $0.coin == t.coin }?.size ?? 0), rest = max(0, t.size - held)
            guard rest > 0 else { continue }
            let stops = orders.filter { $0.coin == t.coin && $0.isTrigger && ($0.orderType ?? "").contains("Stop") }.compactMap(\.triggerPx)
            guard let mark = marks[t.coin], let stop = t.isBuy ? stops.max() : stops.min() else { return nil }
            total += max(0, t.isBuy ? mark - stop : stop - mark) * rest
        }
        return total
    }

    /// What the user has in a vault: its equity and what can be withdrawn now (lockups hold the rest).
    public static func vaultEquity(user: String, vault: String) async throws -> (equity: Decimal, withdrawable: Decimal, lockedUntil: Date?) {
        struct Row: Decodable { let vaultAddress: String; let equity: String; let lockedUntilTimestamp: Double? }
        let rows = try JSONDecoder().decode([Row].self, from: try await info(["type": "userVaultEquities", "user": user]))
        guard let row = rows.first(where: { $0.vaultAddress.lowercased() == vault.lowercased() }) else { return (0, 0, nil) }
        let equity = Decimal(string: row.equity) ?? 0
        let until = row.lockedUntilTimestamp.map { Date(timeIntervalSince1970: $0 / 1000) }
        let unlocked = (until ?? .distantPast) <= Date()
        return (equity, unlocked ? equity : 0, unlocked ? nil : until)
    }

    /// The latest fill that closed (part of) a position in `coin`: price and realised PnL.
    public static func lastClose(_ user: String, coin: String) async throws -> (price: Decimal, pnl: Decimal, time: Date)? {
        struct Fill: Decodable { let coin: String; let px: String; let closedPnl: String; let dir: String; let time: Double }
        let fills = try JSONDecoder().decode([Fill].self, from: try await info(["type": "userFills", "user": user]))
        guard let f = fills.filter({ $0.coin == coin && $0.dir.hasPrefix("Close") }).max(by: { $0.time < $1.time }) else { return nil }
        return (Decimal(string: f.px) ?? 0, Decimal(string: f.closedPnl) ?? 0, Date(timeIntervalSince1970: f.time / 1000))
    }

    /// Open orders on the main exchange and the HIP-3 ones ihatecrypto shows; coins are unique («xyz:CL»).
    public static func openOrders(_ user: String) async throws -> [Order] {
        var out: [Order] = []
        for dex in [nil] + Hyperliquid.hip3Dexes.map(Optional.some) {
            var body = ["type": "frontendOpenOrders", "user": user]
            body["dex"] = dex
            out += try JSONDecoder().decode([Order].self, from: try await info(body))
        }
        return out
    }

    /// A TWAP the exchange still runs: its id, coin, whole size and side.
    public struct Twap: Sendable, Equatable {
        public let id: UInt64
        public let coin: String
        public let size: Decimal
        public let isBuy: Bool
    }

    /// The TWAPs still running, on `coin` or all of them. twapHistory is a log, a row per change («activated», then
    /// «finished», «terminated», «stopped» or «error», read live 2026-11-05): one runs while no row of its id has ended it.
    public static func runningTwaps(_ user: String, coin: String? = nil) async throws -> [Twap] {
        struct State: Decodable { let coin: String; let sz: String?; let side: String? }
        struct Status: Decodable { let status: String }
        struct Row: Decodable { let state: State; let status: Status; let twapId: UInt64? }
        // An account Hyperliquid hasn't seen answers null: no TWAPs.
        let rows = try JSONDecoder().decode([Row]?.self, from: try await info(["type": "twapHistory", "user": user])) ?? []
        let ended = Set(rows.filter { ["finished", "terminated", "stopped", "error"].contains($0.status.status) }.compactMap(\.twapId))
        var seen = Set<UInt64>()
        return rows.compactMap { r in
            guard let id = r.twapId, !ended.contains(id), coin.map({ $0 == r.state.coin }) ?? true, seen.insert(id).inserted else { return nil }
            return Twap(id: id, coin: r.state.coin, size: r.state.sz.flatMap { Decimal(string: $0) } ?? 0, isBuy: r.state.side == "B")
        }
    }

    /// Positions on the main exchange and the HIP-3 ones.
    public static func positions(_ user: String) async throws -> [Position] {
        var out: [Position] = []
        for dex in [nil] + Hyperliquid.hip3Dexes.map(Optional.some) { out += try await positions(user, dex: dex) }
        return out
    }

    static func positions(_ user: String, dex: String?) async throws -> [Position] {
        struct P: Decodable { let coin: String; let szi: String; let entryPx: String?; let unrealizedPnl: String; let liquidationPx: String? }
        struct Row: Decodable { let position: P }
        struct State: Decodable { let assetPositions: [Row] }
        var body = ["type": "clearinghouseState", "user": user]
        body["dex"] = dex
        let state = try JSONDecoder().decode(State.self, from: try await info(body))
        return state.assetPositions.map { r in
            Position(coin: r.position.coin, size: Decimal(string: r.position.szi) ?? 0, entry: Decimal(string: r.position.entryPx ?? "") ?? 0,
                     unrealizedPnl: Decimal(string: r.position.unrealizedPnl) ?? 0, liquidation: r.position.liquidationPx.flatMap { Decimal(string: $0) })
        }
    }

    /// The leverage the account has set on `coin` with isolated margin: what an entry there uses when nothing is sent
    /// first. nil for cross margin, a coin Hyperliquid doesn't know and no answer.
    public static func isolatedLeverage(_ user: String, coin: String) async -> Int? {
        struct Leverage: Decodable { let type: String; let value: Int }
        struct Row: Decodable { let leverage: Leverage }
        guard let data = try? await info(["type": "activeAssetData", "user": user, "coin": coin]),
              let row = try? JSONDecoder().decode(Row.self, from: data), row.leverage.type == "isolated" else { return nil }
        return row.leverage.value
    }

    static func info(_ body: [String: String]) async throws -> Data {
        var request = URLRequest(url: HyperliquidAPI.info, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await URLSession.shared.data(for: request).0
    }
}

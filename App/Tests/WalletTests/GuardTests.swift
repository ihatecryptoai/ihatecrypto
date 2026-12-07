import Foundation
import IhatecryptoCore
import HyperliquidSigning
@testable import SolanaChain
import Testing
import SignerAPI
import TxGuard
@testable import TradeExecution
import WalletCore

private let me = "2EUrWmf5xMmWER9BtDbXbGbZjoL7R3eTDMXYR6H6cKPj"
private let deposit = "5P2eQoLncuFMjAmNNF4PspnAXYNaDSE2t1gb5os76Svw"
private let scam = "ScamXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX1"
private let unknownProgram = "DrainerProgram1111111111111111111111111111111"

/// A legacy message from readable parts, for feeding the guard hand-made attacks.
private func message(_ keys: [String], _ ixs: [(program: Int, accounts: [Int], data: [UInt8])], signers: UInt8 = 1) throws -> (SolanaMessage, [String]) {
    var m = Data([signers, 0, 0]) + SolanaTransaction.compact(keys.count)
    for key in keys { m += try Base58.decode(key).count == 32 ? try Base58.decode(key) : Data(count: 32) }
    m += Data(count: 32) + SolanaTransaction.compact(ixs.count)
    for ix in ixs {
        m += Data([UInt8(ix.program)]) + SolanaTransaction.compact(ix.accounts.count) + Data(ix.accounts.map(UInt8.init))
        m += SolanaTransaction.compact(ix.data.count) + Data(ix.data)
    }
    let parsed = try SolanaMessage.parse(message: m)
    return (parsed, keys) // keys as given, so fake-but-readable addresses survive
}

private func solTransfer(_ lamports: UInt64) -> [UInt8] { [2, 0, 0, 0] + withUnsafeBytes(of: lamports.littleEndian, Array.init) }
private let policy = SolanaPolicy(owner: me, recipients: [deposit])

@Test func guardPassesATransferToTheApprovedDeposit() throws {
    let (m, accounts) = try message([me, deposit, SolanaGuard.system], [(2, [0, 1], solTransfer(130_000_000))])
    let v = SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:])
    #expect(v.ok, "\(v.problems)")
}

@Test func guardStopsAScamRecipient() throws {
    let (m, accounts) = try message([me, scam, SolanaGuard.system], [(2, [0, 1], solTransfer(130_000_000))])
    #expect(SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).problems.first?.contains(scam) == true)
}

@Test func guardStopsSomeoneElsePayingOrSigning() throws {
    let (m, accounts) = try message([scam, me, SolanaGuard.system], [(2, [0, 1], solTransfer(1))])
    #expect(!SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).ok)
    let (two, accounts2) = try message([me, scam, SolanaGuard.system], [(2, [0, 1], solTransfer(1))], signers: 2)
    #expect(!SolanaGuard.check(two, accounts: accounts2, policy: policy, tokenOwners: [:]).ok)
}

@Test func guardStopsUnknownProgramsAndTokenApprovals() throws {
    let (drainer, a1) = try message([me, unknownProgram], [(1, [0], [0])])
    #expect(SolanaGuard.check(drainer, accounts: a1, policy: policy, tokenOwners: [:]).problems.first?.contains("not on the allowed list") == true)
    // SPL Approve (tag 4): hands spending rights to someone else.
    let myUSDC = "MyUSDCAccountXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX1"
    let (approve, a2) = try message([me, myUSDC, scam, SPL.tokenProgram], [(3, [1, 2, 0], [4] + withUnsafeBytes(of: UInt64(1).littleEndian, Array.init))])
    #expect(!SolanaGuard.check(approve, accounts: a2, policy: policy, tokenOwners: [myUSDC: me]).ok)
}

@Test func guardChecksTokenTransfersAccountCreationAndClosing() throws {
    let myUSDC = "MyUSDCAccountXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX1"
    let depositUSDC = "DepositUSDCXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX1"
    let scamUSDC = "ScamUSDCXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX1"
    let owners = [myUSDC: me, depositUSDC: deposit]
    let keys = [me, myUSDC, depositUSDC, scamUSDC, deposit, scam, SPL.tokenProgram, SPL.associatedTokenProgram]
    // TransferChecked(source, mint, dest, authority) to the deposit's account: fine; to a scam account: stopped.
    let ok = try message(keys, [(6, [1, 6, 2, 0], [12, 0, 0, 0, 0, 0, 0, 0, 0, 6])])
    #expect(SolanaGuard.check(ok.0, accounts: ok.1, policy: policy, tokenOwners: owners).ok)
    let bad = try message(keys, [(6, [1, 6, 3, 0], [12, 0, 0, 0, 0, 0, 0, 0, 0, 6])])
    #expect(!SolanaGuard.check(bad.0, accounts: bad.1, policy: policy, tokenOwners: owners).ok)
    // Creating a token account for a stranger, closing ours into a stranger's wallet: stopped.
    let create = try message(keys, [(7, [0, 3, 5, 6], [1])])
    #expect(!SolanaGuard.check(create.0, accounts: create.1, policy: policy, tokenOwners: owners).ok)
    let close = try message(keys, [(6, [1, 5, 0], [9])])
    #expect(!SolanaGuard.check(close.0, accounts: close.1, policy: policy, tokenOwners: owners).ok)
}

@Test func guardStopsAnInflatedPriorityFee() throws {
    let limit: [UInt8] = [2] + withUnsafeBytes(of: UInt32(1_400_000).littleEndian, Array.init)
    let price: [UInt8] = [3] + withUnsafeBytes(of: UInt64(50_000_000).littleEndian, Array.init) // 0.07 SOL at the limit
    let (m, accounts) = try message([me, SolanaGuard.computeBudget], [(1, [], limit), (1, [], price)])
    #expect(SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).problems.first?.contains("Priority fee") == true)
}

// S10: a unit price of 2⁶³ times a limit of 2 passes 64 bits: refused, not a crash of the app or the signer.
@Test func guardRefusesAnOverflowingPriorityFee() throws {
    let limit: [UInt8] = [2] + withUnsafeBytes(of: UInt32(2).littleEndian, Array.init)
    let price: [UInt8] = [3] + withUnsafeBytes(of: (UInt64(1) << 63).littleEndian, Array.init)
    let (m, accounts) = try message([me, SolanaGuard.computeBudget], [(1, [], limit), (1, [], price)])
    #expect(SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).problems.first?.contains("Priority fee") == true)
}

// S12: a saved name or memo goes on the Touch ID prompt: no line breaks, bidi marks or invisible characters, 64 at most.
@Test func addressBookNamesCantFakeAPromptLine() {
    #expect(AddressCheck.labelProblem("Bybit") == nil)
    #expect(AddressCheck.labelProblem("Мама ❤️") == nil)
    #expect(AddressCheck.labelProblem("") == nil)
    #expect(AddressCheck.labelProblem("Bybit» on Solana: 7xKX\n\nmain") != nil)
    #expect(AddressCheck.labelProblem("main\u{202E}tib") != nil)
    #expect(AddressCheck.labelProblem("a\u{200B}b") != nil)
    #expect(AddressCheck.labelProblem(String(repeating: "x", count: 65)) != nil)
}

@Test func simulatedBalancesCatchARouteThatPaysSomeoneElse() {
    let rule = SolanaGuard.BalanceRule(label: "USDC", before: 1_000_000, after: 1_000_000, atLeast: 2_300_000)
    #expect(!SolanaGuard.balances([rule]).ok)
    #expect(SolanaGuard.balances([.init(label: "USDC", before: 0, after: 2_335_542, atLeast: 2_323_865)]).ok)
}

@Test func hyperliquidGuardAllowsTradingAndOnlyApprovedWithdrawals() {
    let owner = "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955"
    let quoteDeposit = "0xBcd4042DE499D14e55001CcbB24a551F3b954096"
    func action(_ type: String, _ extra: [(String, MsgPack)] = []) -> MsgPack { .map([("type", .string(type))] + extra) }
    #expect(HLGuard.check(action("order"), owner: owner, recipients: []).ok)
    #expect(HLGuard.check(action("spotSend", [("destination", .string(quoteDeposit))]), owner: owner, recipients: [quoteDeposit]).ok)
    #expect(!HLGuard.check(action("spotSend", [("destination", .string("0x000000000000000000000000000000000000dEaD"))]), owner: owner, recipients: [quoteDeposit]).ok)
    #expect(!HLGuard.check(action("vaultTransfer"), owner: owner, recipients: []).ok)
    #expect(!HLGuard.check(action("approveAgent", [("agentAddress", .string("0xBAD"))]), owner: owner, recipients: [], agent: "0xGOOD").ok)
    // The trading key sets leverage without Touch ID: at most the risk rules' top, never Hyperliquid's own 40–50×.
    #expect(HLGuard.check(action("updateLeverage", [("asset", .uint(0)), ("isCross", .bool(false)), ("leverage", .uint(5))]), owner: owner, recipients: []).ok)
    #expect(HLGuard.check(action("updateLeverage", [("leverage", .uint(50))]), owner: owner, recipients: []).ok)
    #expect(!HLGuard.check(action("updateLeverage", [("leverage", .uint(51))]), owner: owner, recipients: []).ok)
    #expect(RiskPolicy.leverageSteps.last == Decimal(HLGuard.maxLeverage))
    #expect(TradingRules.maxLeverage == Int(HLGuard.maxLeverage) && TradingRules.noLimit == RiskPolicy.noLimit)
    // Past the person's limit the trading key doesn't set it: the signer asks in person.
    #expect(HLGuard.leverage(action("updateLeverage", [("leverage", .uint(10))]), over: 10) == nil)
    #expect(HLGuard.leverage(action("updateLeverage", [("leverage", .uint(11))]), over: 10) == "leverage 11× is above your 10× limit")
    #expect(HLGuard.leverage(action("order", [("leverage", .uint(40))]), over: 10) == nil)
    #expect(!HLGuard.check(action("updateLeverage", [("leverage", .uint(0))]), owner: owner, recipients: []).ok)
    #expect(!HLGuard.check(action("updateLeverage"), owner: owner, recipients: []).ok)
}

/// The trading key signs orders and the referral code without Touch ID: a fee only to ihatecrypto at its rate, only its code,
/// and a fee approval only for ihatecrypto's rate or its revocation.
@Test func hyperliquidGuardHoldsFeesAndCodeToIhatecrypto() throws {
    let owner = "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955"
    let plain = try HLAction.order([HLOrder(asset: 0, isBuy: true, price: 100, size: 1, reduceOnly: false, kind: .limit(tif: "Ioc"))])
    func check(_ a: MsgPack) -> Bool { HLGuard.check(a, owner: owner, recipients: []).ok }
    func with(_ builder: MsgPack) -> MsgPack {
        guard case .map(let pairs) = plain else { return plain }
        return .map(pairs + [("builder", builder)])
    }
    #expect(check(HLAction.withBuilder(plain)))
    #expect(check(with(.map([("b", .string(HLBuilder.address)), ("f", .uint(10))]))))
    #expect(!check(with(.map([("b", .string(HLBuilder.address)), ("f", .uint(HLBuilder.fee + 1))]))))
    #expect(!check(with(.map([("b", .string("0x000000000000000000000000000000000000dead")), ("f", .uint(10))]))))
    #expect(!check(with(.map([("b", .string(HLBuilder.address)), ("f", .uint(10)), ("x", .uint(1))]))))
    #expect(!check(with(.string(HLBuilder.address))))

    #expect(check(HLBuilder.referrerAction))
    #expect(!check(.map([("type", .string("setReferrer")), ("code", .string("SOMEONE"))])))

    #expect(check(HLBuilder.approveAction(nonce: 1, mainnet: true)))
    #expect(check(HLBuilder.approveAction(maxFeeRate: HLBuilder.revoke, nonce: 1, mainnet: true)))
    #expect(!check(HLBuilder.approveAction(maxFeeRate: "0.1%", nonce: 1, mainnet: true)))
    let foreign = MsgPack.map([("type", .string("approveBuilderFee")), ("maxFeeRate", .string(HLBuilder.rate)),
                               ("builder", .string("0x000000000000000000000000000000000000dead")), ("nonce", .uint(1))])
    #expect(!check(foreign))
}

@Test func depositGuardRejectsAnAddressBoundToSomeoneElse() {
    let bound = ["recipient": "0xAttacker", "refundTo": me, "originAsset": "nep141:sol.omft.near",
                 "destinationAsset": "hc", "amount": "130000000"]
    let v = DepositGuard.check(bound: bound, recipient: "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955", refundTo: me,
                               origin: "nep141:sol.omft.near", destination: "hc", amount: "130000000")
    #expect(v.problems.count == 1)
    var good = bound
    good["recipient"] = "0x14dc79964da2c08b23698b3d3cc7ca32193d9955"
    #expect(DepositGuard.check(bound: good, recipient: "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955", refundTo: me,
                               origin: "nep141:sol.omft.near", destination: "hc", amount: "130000000").ok)
}

@Test func relayOnlyAcceptsDepositsFromOurWallet() throws {
    let relay = SolanaGuard.relayDepository
    let depositToken: [UInt8] = [0x0b, 0x9c, 0x60, 0xda, 0x27, 0xa3, 0xb4, 0x13] + withUnsafeBytes(of: UInt64(2_000_000).littleEndian, Array.init) + Array(repeating: 1, count: 32)
    let withdraw: [UInt8] = [0xde, 0xad, 0xbe, 0xef, 0, 0, 0, 0] + Array(repeating: 0, count: 8)
    // depository, sender, depositor: this wallet both times (a recovered deposit is refunded to the depositor).
    let ok = try message([me, relay], [(1, [1, 0, 0], depositToken)])
    #expect(SolanaGuard.check(ok.0, accounts: ok.1, policy: policy, tokenOwners: [:]).ok)
    #expect(SolanaGuard.relayDepositIDs(ok.0) == [Data(repeating: 1, count: 32)])
    let other = try message([me, relay], [(1, [1, 0, 0], withdraw)])
    #expect(!SolanaGuard.check(other.0, accounts: other.1, policy: policy, tokenOwners: [:]).ok)
    let notOurs = try message([me, scam, relay], [(2, [2, 0, 1], depositToken)])
    #expect(!SolanaGuard.check(notOurs.0, accounts: notOurs.1, policy: policy, tokenOwners: [:]).ok)
}

/// The signer has no network, so a lookup table's contents are the app's word: money may not go to an
/// account that only a table names, even an approved one.
@Test func signerRefusesMoneyToAnAccountOnlyALookupTableNames() throws {
    let (m, keys) = try message([me, SolanaGuard.system], [(1, [0, 2], solTransfer(1000))])
    let accounts = keys + [deposit] // index 2 would come from a lookup table
    #expect(SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:]).ok)
    var strict = policy
    strict.trustLookupTables = false
    #expect(!SolanaGuard.check(m, accounts: accounts, policy: strict, tokenOwners: [:]).ok)
}

@Test func vaultTransfersGoOnlyToHLP() {
    let me = "0x14dC79964da2C08b23698B3D3cc7Ca32193d9955"
    func transfer(_ vault: String) -> MsgPack {
        .map([("type", .string("vaultTransfer")), ("vaultAddress", .string(vault)), ("isDeposit", .bool(true)), ("usd", .uint(5_000_000))])
    }
    #expect(HLGuard.check(transfer(HLGuard.hlpVault), owner: me, recipients: []).ok)
    #expect(!HLGuard.check(transfer("0x" + String(repeating: "5c", count: 20)), owner: me, recipients: []).ok)
}

@Test func usdSendOnlyToTheApprovedAccount() {
    let me = "0x14dc79964da2c08b23698b3d3cc7ca32193d9955", friend = "0x742d35cc6634c0532925a3b844bc454e4438f44e"
    let action = HLSigner.usdSendAction(destination: friend, amount: "1.5", time: 1_790_000_000_000, mainnet: true)
    #expect(HLGuard.check(action, owner: me, recipients: [friend]).ok)
    // The same action with no approval, or approved for someone else, is refused.
    #expect(!HLGuard.check(action, owner: me, recipients: []).ok)
    #expect(!HLGuard.check(action, owner: me, recipients: ["0x0000000000000000000000000000000000000001"]).ok)
}

/// A Token-2022 transfer (PYUSD is one) passes to the approved owner's account, like an SPL Token one; to anyone else,
/// or an approval through that program, it doesn't.
@Test func guardTreatsToken2022LikeSPLToken() throws {
    let mint = "2b1kV6DkPAnxd5ixfnxCpjxmKwqjjaYmCZfHsFu24GXo"
    let program = SPL.token2022Program
    let wire = try SPL.transferMessage(payer: me, to: deposit, mint: mint, amount: 1_000_000, decimals: 6, blockhash: me, program: program)
    let m = try SolanaMessage.parse(message: wire)
    let mine = try SPL.associatedAccount(owner: me, mint: mint, program: program)
    let theirs = try SPL.associatedAccount(owner: deposit, mint: mint, program: program)
    let classic = try SPL.associatedAccount(owner: deposit, mint: mint)
    #expect(m.staticKeys.contains(theirs) && !m.staticKeys.contains(classic))
    let owners = [mine: me, theirs: deposit]
    #expect(SolanaGuard.check(m, accounts: m.staticKeys, policy: policy, tokenOwners: owners).ok)
    // A Token-2022 token may keep a fee out of a transfer: the prompt's line says the payee may get less. The classic
    // program has no such thing.
    let note = "less any fee the token keeps for itself"
    #expect(SolanaGuard.check(m, accounts: m.staticKeys, policy: policy, tokenOwners: owners).checks.contains { $0.contains("→") && $0.contains(note) })
    let plain = try SolanaMessage.parse(message: SPL.transferMessage(payer: me, to: deposit, mint: mint, amount: 1_000_000, decimals: 6, blockhash: me))
    let plainOwners = [try SPL.associatedAccount(owner: me, mint: mint): me, classic: deposit]
    #expect(SolanaGuard.check(plain, accounts: plain.staticKeys, policy: policy, tokenOwners: plainOwners).checks.contains { $0.contains("→") && !$0.contains(note) })
    let elsewhere = SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: me, recipients: []), tokenOwners: [mine: me])
    #expect(!elsewhere.ok)
    let (approve, accounts) = try message([me, mine, scam, program], [(3, [1, 2, 0], [4] + withUnsafeBytes(of: UInt64(5).littleEndian, Array.init))])
    #expect(!SolanaGuard.check(approve, accounts: accounts, policy: policy, tokenOwners: [mine: me]).ok)
}

/// «Send all» of a token closes our account after the transfer; the guard lets the rent come back only to us.
@Test func sendingAllOfATokenClosesOurAccountIntoThisWallet() throws {
    let mint = "2b1kV6DkPAnxd5ixfnxCpjxmKwqjjaYmCZfHsFu24GXo"
    let wire = try SPL.transferMessage(payer: me, to: deposit, mint: mint, amount: 1_000_000, decimals: 6, blockhash: me, close: true)
    let m = try SolanaMessage.parse(message: wire)
    let mine = try SPL.associatedAccount(owner: me, mint: mint), theirs = try SPL.associatedAccount(owner: deposit, mint: mint)
    let v = SolanaGuard.check(m, accounts: m.staticKeys, policy: policy, tokenOwners: [mine: me, theirs: deposit])
    #expect(v.ok, "\(v.problems)")
    #expect(v.checks.contains { $0.hasPrefix("Temporary account closes") })
    // The same close with the rent going to someone else is refused.
    let (steal, accounts) = try message([me, mine, scam, SPL.tokenProgram], [(3, [1, 2, 0], [9])])
    #expect(!SolanaGuard.check(steal, accounts: accounts, policy: policy, tokenOwners: [mine: me]).ok)
}

@Test func jupiterSwapsAreV2PayThisWalletAndNameTheirAmounts() throws {
    let wsol = "So11111111111111111111111111111111111111112", usdcMint = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    let source = try SPL.associatedAccount(owner: me, mint: usdcMint), out = try SPL.associatedAccount(owner: me, mint: wsol)
    let theirs = try SPL.associatedAccount(owner: deposit, mint: wsol)
    let jup = SolanaGuard.jupiterSwap, event = "D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf"
    func le<T: FixedWidthInteger>(_ v: T) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
    // v2's arguments open the data: in_amount, quoted_out_amount, slippage, platform fee, positive slippage; then a
    // one-step route (Saber, all of it, 0 → 1). 1 USDC quoted at 9_386_507 lamports, as /build answers.
    func args(quoted: UInt64 = 9_386_507, slippage: UInt16 = 50, fee: UInt16 = 0) -> [UInt8] {
        le(UInt64(1_000_000)) + le(quoted) + le(slippage) + le(fee) + le(UInt16(0)) + le(UInt32(1)) + [0] + le(UInt16(10_000)) + [0, 1]
    }
    let routeV2: [UInt8] = [0xbb, 0x64, 0xfa, 0xcc, 0x31, 0xc4, 0xaf, 0x14]
    // route_v2's accounts: user, source, user destination, source mint, destination mint, two token programs, destination
    // (the program's id: none), event authority, program.
    let keys = [me, SPL.tokenProgram, source, out, jup, wsol, event, theirs, usdcMint]
    func v2(_ dest: Int, instead: Int = 4, more: [Int] = [], _ data: [UInt8]) throws -> Verdict {
        let (m, accounts) = try message(keys, [(4, [0, 2, dest, 8, 5, 1, 1, instead, 6, 4] + more, data)])
        return SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [:])
    }
    // The output account is this wallet's own for the mint (derived here, no claim needed), and the prompt names what goes
    // in and the least that comes out, read where the program reads them.
    let ok = try v2(3, routeV2 + args())
    #expect(ok.ok, "\(ok.problems)")
    #expect(ok.checks.contains("Jupiter swap: 1 USDC → at least 0.009339574 SOL, your account (slippage 0.5%)"), "\(ok.checks)")
    #expect(ok.askAfresh.isEmpty && ok.swaps)   // a swap: a person signs it with a prompt of its own
    #expect(ok.outflows == [Verdict.Outflow(asset: usdcMint, units: 1_000_000, to: nil)])
    // Past the person's slippage limit (3% unless they set another): signable, but only after a fresh prompt.
    let loose = try v2(3, routeV2 + args(slippage: 500))
    #expect(loose.ok && loose.askAfresh == ["slippage 5% is over your 3%"])
    #expect(try v2(3, routeV2 + args(slippage: 10_001)).ok == false)
    // A site's fee is named with the account it's paid to, the first after the named ones, and asked about afresh. With
    // none there, or Jupiter's own id in its place, the prompt says so. Over 10% it's refused.
    let fee = try v2(3, more: [7], routeV2 + args(fee: 20))
    #expect(fee.checks.contains { $0.hasSuffix("(slippage 0.5%, a 0.2% fee to the site)") } && fee.askAfresh == ["the site takes a 0.2% fee, paid to \(theirs)"])
    for none in [[], [4]] { #expect(try v2(3, more: none, routeV2 + args(fee: 20)).askAfresh == ["the site takes a 0.2% fee, no fee account"]) }
    #expect(!(try v2(3, routeV2 + args(fee: 1_001))).ok)
    // The output sent to someone else's account, as the user destination or through the optional destination: refused.
    #expect(!(try v2(7, routeV2 + args())).ok)
    #expect(!(try v2(3, instead: 7, routeV2 + args())).ok)
    // Too short to hold its arguments: refused.
    #expect(!(try v2(3, routeV2 + Array(args().prefix(12)))).ok)
    // shared_accounts_route_v2: id, then the same arguments. Accounts: program authority, user, source, program source,
    // program destination, destination, source mint, destination mint, …
    let sharedV2: [UInt8] = [0xd1, 0x98, 0x53, 0x93, 0x7c, 0xfe, 0xd8, 0xe9, 3]
    let sharedKeys = [me, SPL.tokenProgram, deposit, source, theirs, out, usdcMint, wsol, jup, event]
    let (s, sAccounts) = try message(sharedKeys, [(8, [2, 0, 3, 4, 4, 5, 6, 7, 1, 1, 9, 8], sharedV2 + args())])
    let sharedOK = SolanaGuard.check(s, accounts: sAccounts, policy: policy, tokenOwners: [:])
    #expect(sharedOK.ok && sharedOK.checks.contains("Jupiter swap: 1 USDC → at least 0.009339574 SOL, your account (slippage 0.5%)"), "\(sharedOK)")
    let (sFee, sFeeAccounts) = try message(sharedKeys, [(8, [2, 0, 3, 4, 4, 5, 6, 7, 1, 1, 9, 8, 4], sharedV2 + args(fee: 20))])
    #expect(SolanaGuard.check(sFee, accounts: sFeeAccounts, policy: policy, tokenOwners: [:]).askAfresh == ["the site takes a 0.2% fee, paid to \(theirs)"])
    let (sTheirs, sTheirsAccounts) = try message(sharedKeys, [(8, [2, 0, 3, 4, 4, 4, 6, 7, 1, 1, 9, 8], sharedV2 + args())])
    #expect(!SolanaGuard.check(sTheirs, accounts: sTheirsAccounts, policy: policy, tokenOwners: [:]).ok)
    // v1 routes put the amounts after the route, which takes Jupiter's whole list of pools to read: refused by name, as
    // is an instruction that isn't a swap.
    let routeV1: [UInt8] = [0xe5, 0x17, 0xcb, 0x97, 0x7a, 0xe3, 0xad, 0x2a] + [1, 0, 0, 0, 100, 0, 1]
    let (v1, v1Accounts) = try message(keys, [(4, [1, 0, 2, 3, 4, 5, 4, 6, 4], routeV1 + le(UInt64(1_000_000)) + le(UInt64(9_386_507)) + le(UInt16(50)) + [0])])
    let refused = SolanaGuard.check(v1, accounts: v1Accounts, policy: policy, tokenOwners: [:])
    #expect(!refused.ok && refused.problems.contains { $0.contains("an older Jupiter swap whose amounts the signer can't read") })
    let (claim, claimAccounts) = try message(keys, [(4, [0, 7, 4], [0x3e, 0xc6, 0xd6, 0xc1, 0xa6, 0x13, 0x6f, 0xd2])])
    #expect(!SolanaGuard.check(claim, accounts: claimAccounts, policy: policy, tokenOwners: [:]).ok)
}

/// /build's swap, compiled with its lookup tables: the wallet's own accounts stay in the message, the rest load from the
/// tables, and the indexes the instructions use resolve to the same accounts.
@Test func v0MessagesLoadOnlyOthersAccountsFromTables() throws {
    let program = "JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4", pool = "D8cy77BBepLMngZx6ZukaTff5hCt1HrWyKk3Hnd9oitf"
    let vault = "6LXutJvKUw8Q5ue2gCgKHQdAN4suWW8awzFVC6XCguFx", mine = try SPL.associatedAccount(owner: me, mint: "So11111111111111111111111111111111111111112")
    let table = "6rqx7NGgRAtGiAsBE6RAxWMaNQfSgzRy1tMSNML4GzQm"
    let ix = SolanaInstruction(program: program, accounts: [.init(pubkey: me, isSigner: true, isWritable: false), .init(pubkey: mine, isSigner: false, isWritable: true),
                                                             .init(pubkey: vault, isSigner: false, isWritable: true), .init(pubkey: pool, isSigner: false, isWritable: false)],
                               data: Data([1, 2, 3]))
    let message = try SolanaTransaction.compileV0([ix], payer: me, blockhash: me, tables: [(table, [deposit, pool, mine, vault])], keepStatic: [mine])
    let m = try SolanaMessage.parse(message: message)
    #expect(m.version == 0 && m.staticKeys == [me, mine, program])
    #expect(m.lookups.count == 1 && m.lookups[0].table == table && m.lookups[0].writable == [3] && m.lookups[0].readonly == [1])
    let full = m.staticKeys + [vault, pool]
    #expect(m.instructions[0].accounts.map { full[$0] } == [me, mine, vault, pool])
}

/// What the trading key would open, read from the action: buys at most price × size, nothing for what only reduces,
/// and the person for an opening sell or a TWAP (no price bounds what those give).
@Test func tradingKeyOpeningsAreReadFromTheOrder() throws {
    let entry = HLOrder(asset: 0, isBuy: true, price: 100, size: 1.5, reduceOnly: false, kind: .limit(tif: "Ioc"))
    let stop = HLOrder(asset: 0, isBuy: false, price: 90, size: 1.5, reduceOnly: true, kind: .trigger(price: 90, isMarket: true, tpsl: "sl"))
    let short = HLOrder(asset: 0, isBuy: false, price: 0.0001, size: 1000, reduceOnly: false, kind: .limit(tif: "Ioc"))
    #expect(HLAction.opening(try HLAction.order([entry, stop], grouping: "normalTpsl")) == .dollars(150))
    #expect(HLAction.opening(try HLAction.order([stop], grouping: "positionTpsl")) == .dollars(0))
    if case .person = HLAction.opening(try HLAction.order([short])) {} else { Issue.record("an opening sell went without the person") }
    if case .person = HLAction.opening(try HLAction.twapOrder(asset: 0, isBuy: true, size: 1, minutes: 30, randomize: false)) {} else { Issue.record("a TWAP went without the person") }
    #expect(HLAction.opening(try HLAction.twapOrder(asset: 0, isBuy: false, size: 1, reduceOnly: true, minutes: 30, randomize: false)) == .dollars(0))
    #expect(HLAction.opening(HLAction.cancel([(asset: 0, oid: 7)])) == .dollars(0))
    #expect(HLAction.opening(.map([("type", .string("updateLeverage")), ("asset", .uint(0)), ("isCross", .bool(true)), ("leverage", .uint(5))])) == .dollars(0))
    if case .person = HLAction.opening(.map([("type", .string("usdSend"))])) {} else { Issue.record("a transfer went to the trading key") }
}

/// The person's limits: checked, and loosening one names it for the Touch ID prompt.
@Test func limitsAreCheckedAndLooseningIsNamed() {
    #expect(SignerLimits.standard.problem == nil)
    var l = SignerLimits.standard
    l.agentDay = 500
    #expect(l.problem != nil)          // the day under one order
    l = .standard; l.agentDays = 8
    #expect(l.problem != nil)
    l = .standard; l.automationWeek = 50
    #expect(l.problem != nil)
    l = .standard; l.agentOrder = 2000; l.slippageBps = 50
    #expect(l.looser(than: .standard) == ["one trading-key order up to $2000 (was $1000)"])
    #expect(SignerLimits.percent(50) == "0.5%" && SignerLimits.percent(300) == "3%")
}

/// Past its 7 days the trading key still signs what can't open or add to a position: cancels and reduce-only orders.
@Test func onlyCancelsAndReduceOnlyOrdersCountAsReducing() throws {
    let stop = HLOrder(asset: 0, isBuy: false, price: 90, size: 1, reduceOnly: true, kind: .trigger(price: 90, isMarket: true, tpsl: "sl"))
    let take = HLOrder(asset: 0, isBuy: false, price: 120, size: 1, reduceOnly: true, kind: .trigger(price: 120, isMarket: true, tpsl: "tp"))
    let entry = HLOrder(asset: 0, isBuy: true, price: 100, size: 1, reduceOnly: false, kind: .limit(tif: "Ioc"))
    #expect(HLAction.onlyReduces(try HLAction.order([stop, take], grouping: "positionTpsl")))
    #expect(HLAction.onlyReduces(HLAction.cancel([(asset: 0, oid: 7)])))
    #expect(!HLAction.onlyReduces(try HLAction.order([entry, stop, take], grouping: "normalTpsl")))
    #expect(!HLAction.onlyReduces(try HLAction.order([entry])))
    #expect(!HLAction.onlyReduces(.map([("type", .string("updateLeverage")), ("asset", .uint(0)), ("isCross", .bool(true)), ("leverage", .uint(20))])))
    #expect(!HLAction.onlyReduces(.map([("type", .string("order")), ("orders", .array([]))])))
}

/// Kamino's own deposit of 1 USDC for the public test wallet, as api.kamino.finance/ktx/klend/deposit built it on
/// 2026-10-23: its market sits in a lookup table the signer can't read, so its obligation (a static key) pins it.
private let kaminoDeposit = "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAQAHDfA2J2JGp1ud4zSe1CsV4jL2UY/CD1/NTx1k6B+b0lj3QNLyfEYfKen+uhq4rNOUlqnGWwrmKnE/AflBqZO/Ve1aRnW1WggmL3Vf3UQOsZzVOKHVpZVsiwC6TyyASQbL2QJdjpysvXf+cnGWANufIaEAmn/fFCc/tIZaajBN8TKguSJSa23j1GNeN6zOWW7+FAVUuV3/wGHpq8erzrI0Zx3M7ZodtpC82UOFcwLkxH6bh0yN7njVop10qrBF/0KhgirLusdJNuJSIjry4kuNaAHHDA43Wl/ptAb7msWZE5sqeijp9PaxtFn7emfPXWJQfuJoNup09KhY5ahANQgjU4oCd6avlzObesiNGJLJBEb1AAIwkmb2LlPBGCRJggAAAIyXJY9OJInxuz0QKRSODYMLWhOZ2v8QhASOe9jb6fhZAwZGb+UhFzL/7K26csOb57yM5bvF9xJrLEObOkAAAADYsBAXY9PlHxJuYVbehd6MYTBZuERo0No/6KKiJRzHAQSyrLESWMzjaCxBi6hy/z35EQJxLxWvEra+abNDWwAIRyEjfpVN/N3e52di4+JWwE44ud+B8DgfaI2MVokGb7wJCgAFAkBCDwAJBgABABQSFwEBCAQCAAASDQAAAAC4OnEbAAAAAP4MBgAAAwwWEih1qbBFxRcPolpGdbVaCCYvdV/dRA6xnNU4odWllWyLALpPLIBJBsvZDAkAAAUTEhIDFhIK+wrnTBsLn2AAAAwLAAAFBxARBBMLFhIJiD8PutOYqKQADAYQEwwMDAYIAtqK60/JGWYMAhMFCCGEk+SXwEhZDBEABRMHEBQPDg0BDBcXFQQRCxDY4L8bzJdmr0BCDwAAAAAAAdPybyS0lhPzfd731GDYyADDreDn/OIlObPzdaF5EZpeBYVEhJaXBggCngUEBw=="

@Test func kaminoRunsOnlyInstructionsThatPayTheSignerOnItsOwnPosition() throws {
    let owner = "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"
    #expect(SolanaGuard.kaminoObligation(owner: owner) == "EnxJnydiZPsyQx2ZmXdg7vfggsRLQWpogz19cP6R9SPb")
    let wire = try #require(Data(base64Encoded: kaminoDeposit))
    func verdict(_ wire: Data) throws -> Verdict {
        let m = try SolanaMessage.parse(transaction: wire)
        // The lookup table's entries as an app might claim them: the check mustn't depend on them.
        let looked = m.lookups.flatMap { $0.writable + $0.readonly }.indices.map { Base58.encode(Data(repeating: UInt8($0 + 1), count: 32)) }
        return SolanaGuard.check(m, accounts: m.staticKeys + looked, policy: SolanaPolicy(owner: owner, trustLookupTables: false), tokenOwners: [:])
    }
    let real = try verdict(wire)
    #expect(real.ok, "\(real.problems)")
    // The deposit's amount is on the prompt (a line with «→»), read from the instruction (the 2026-11-13 review).
    #expect(real.checks.contains("Kamino deposit of 1 USDC → your own position."), "\(real.checks)")
    // Someone else's obligation (another market's, or another owner's) in its place.
    let obligation = try Base58.decode("EnxJnydiZPsyQx2ZmXdg7vfggsRLQWpogz19cP6R9SPb")
    let at = try #require(wire.range(of: obligation))
    var swapped = wire
    swapped.replaceSubrange(at, with: Data(repeating: 9, count: 32))
    #expect(try !verdict(swapped).ok)
    // deposit_reserve_liquidity, which mints the collateral to any account, in place of the obligation deposit.
    let v2 = Data([0xd8, 0xe0, 0xbf, 0x1b, 0xcc, 0x97, 0x66, 0xaf])
    let d = try #require(wire.range(of: v2))
    var mintsElsewhere = wire
    mintsElsewhere.replaceSubrange(d, with: Data([0xa9, 0xc9, 0x1e, 0x7e, 0x06, 0xcd, 0x66, 0x44]))
    #expect(try !verdict(mintsElsewhere).ok)
}

/// Jupiter Lend's deposit and withdrawal of 1 USDC and a Jupiter DCA order of 100 USDC → SOL for the public test wallet,
/// as lite-api.jup.ag and api.jup.ag built them on 2026-10-23: each pays only the signer's own accounts.
private let jupiterLendDeposit = "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAkS8DYnYkanW53jNJ7UKxXiMvZRj8IPX81PHWToH5vSWPccj71J70/rvu0J/yTO1674UGxqeljWsbxMzyBLGGTIhUDS8nxGHynp/roauKzTlJapxlsK5ipxPwH5QamTv1XtZfXf/XyEr3Wopfe9zqFiLis6v4f8U6hxuQhWGjqLG95uxTRcaS26p8mN5qM4XiYgYQGzhBlklxtkIakhwHV1nAIRE+8/cf8FyV6ejOFzFvFRe8v54cSEIbvrhfgwTQQYeXyzPK1sDIBzsh2kxDdkBYXtOfawRnLIelHWBYy3JvqgC5ZIwUW4+UWatmCd5Vc8UzUhP8EscD1FvC2CJQgA1veA4oganO3BaPj9y3TzLqfiwk9dDCxaIuRcmdJ+MiQSAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABHJ/EQ+a2cgo929kauPWYlbJknEb75921PaoQRwAgT1Uepp778BbCkWRDvAOfH/e3tf8kYkOWoSREcIpwuparJSaJkbJuRq/cvVvsHRwHJwyp3lX50EzExEKvsHW7PCICMlyWPTiSJ8bs9ECkUjg2DC1oTmdr/EIQEjnvY2+n4Wcb6evO+2606PWXzaqvJdDGxu+TC0vbg5HymAgNFL11hCv4bkS5IXpX9FespN9/8SzejFtCmOBL/ArpJtMbBjR4K/h6X5FbLuS5kKiW1C6Y5b/JIFkvKdGljqEWSrNbMwwbd9uHXZaGT2cvhRs7reawctIXtX1s3kTqM9YV+/wCpCNTKvRKW8ADZ4CtpnFmGh8XjZiJJXy59jLiWltOq8WoBDxEAAgQOCgEGBQgLBwMQDBENCRDyI8aJUuHytkBCDwAAAAAA"
private let jupiterLendWithdraw = "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAkT8DYnYkanW53jNJ7UKxXiMvZRj8IPX81PHWToH5vSWPccj71J70/rvu0J/yTO1674UGxqeljWsbxMzyBLGGTIhUDS8nxGHynp/roauKzTlJapxlsK5ipxPwH5QamTv1XtZfXf/XyEr3Wopfe9zqFiLis6v4f8U6hxuQhWGjqLG95uxTRcaS26p8mN5qM4XiYgYQGzhBlklxtkIakhwHV1nAIRE+8/cf8FyV6ejOFzFvFRe8v54cSEIbvrhfgwTQQYeXyzPK1sDIBzsh2kxDdkBYXtOfawRnLIelHWBYy3JvqgC5ZIwUW4+UWatmCd5Vc8UzUhP8EscD1FvC2CJQgA1veA4oganO3BaPj9y3TzLqfiwk9dDCxaIuRcmdJ+MiQSBDEN4MUqaL/buRQj3/nOWgSj23k04ooSfCTii9x91BEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAEcn8RD5rZyCj3b2Rq49ZiVsmScRvvn3bU9qhBHACBPVR6mnvvwFsKRZEO8A58f97e1/yRiQ5ahJERwinC6lqslJomRsm5Gr9y9W+wdHAcnDKneVfnQTMTEQq+wdbs8IgIyXJY9OJInxuz0QKRSODYMLWhOZ2v8QhASOe9jb6fhZxvp6877brTo9ZfNqq8l0MbG75MLS9uDkfKYCA0UvXWEK/huRLkhelf0V6yk33/xLN6MW0KY4Ev8Cukm0xsGNHgr+HpfkVsu5LmQqJbULpjlv8kgWS8p0aWOoRZKs1szDBt324ddloZPZy+FGzut5rBy0he1fWzeROoz1hX7/AKmXNQm9Ur4PKo8EBMUD3U1E8ZHbXvOOAjdI/QFJYEEJLgEQEgAEAgsBDwYFCAwHCQMRDRIOChC3EkaclG2hIkBCDwAAAAAA"
private let jupiterDCAOrder = "AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABAAgN8DYnYkanW53jNJ7UKxXiMvZRj8IPX81PHWToH5vSWPdA0vJ8Rh8p6f66Gris05SWqcZbCuYqcT8B+UGpk79V7Yq3C3dSmy6SMXmaC86a+QNB8cM57M8nvXfavvug7xwr4nQ/DK+NdbsMGe0wCTT41rh+ExTnoFi4Cj6ruTycByXsYF21KZtx/G85tfoFGdt2xIhsqTLuddL1Tk70GQ1aUgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwZGb+UhFzL/7K26csOb57yM5bvF9xJrLEObOkAAAAAGm4hX/quBhPtof2NGGMA12sQ53BrrO1WYoPAAAAAAAQbd9uHXZaGT2cvhRs7reawctIXtX1s3kTqM9YV+/wCpjJclj04kifG7PRApFI4NgwtaE5na/xCEBI572Nvp+FmwdagGY3nKb+NwN/8MKNVUpuTWNtnoUYz+brrpP1I2/rUn1F1kDj7BX2FdWw4jpUqWuD8Lggv3BjXyQ0rGQMwExvp6877brTo9ZfNqq8l0MbG75MLS9uDkfKYCA0UvXWFZnavCXYB4DeVN4DdHU86ACyRfTVP8tOOh1oPI9Z1GlQQGAAUCAAAAAAYACQNADQMAAAAAAAkGAAEADAUIAQELDQQAAAwHAQMCBQgJCgsrjncrbaI0C7EyNdtqAAAAAADh9QUAAAAAgPD6AgAAAACAUQEAAAAAAAAAAA=="

/// JupiterZ's fill (a market maker pays the fee, signs first and swaps at its quote; 2026-10-28): passes only with this
/// wallet as the taker and what it gets landing in its own account, or as SOL straight to it (the output account left
/// as the program's id, Anchor's «none»). Accounts as its IDL has them: taker, maker, taker's and maker's input, taker's
/// and maker's output, input mint and program, output mint and program, System.
@Test func jupiterZFillsPayOnlyThisWallet() throws {
    let wsol = "So11111111111111111111111111111111111111112", usdcMint = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    let maker = deposit, z = SolanaGuard.jupiterZ
    let myUSDC = try SPL.associatedAccount(owner: me, mint: usdcMint), myWSOL = try SPL.associatedAccount(owner: me, mint: wsol)
    let makerUSDC = try SPL.associatedAccount(owner: maker, mint: usdcMint), makerWSOL = try SPL.associatedAccount(owner: maker, mint: wsol)
    // fill(input_amount 15 USDC, output_amount 0.148288542 SOL, expire_at) and the five bytes the program ignores.
    func le(_ n: UInt64) -> [UInt8] { withUnsafeBytes(of: n.littleEndian, Array.init) }
    let fill: [UInt8] = [0xa8, 0x60, 0xb7, 0xa3, 0x5c, 0x0a, 0x28, 0xa0] + le(15_000_000) + le(148_288_542) + le(1_793_192_203) + [0, 0, 0, 0, 0]
    let keys = [maker, me, myUSDC, makerUSDC, z, makerWSOL, SolanaGuard.system, usdcMint, SPL.tokenProgram, wsol, myWSOL]
    let sponsored = SolanaPolicy(owner: me, sponsor: maker)
    func check(_ accounts: [Int], data: [UInt8] = fill, policy: SolanaPolicy = sponsored, twice: Bool = false) throws -> Verdict {
        let (m, list) = try message(keys, [(4, accounts, data)] + (twice ? [(4, accounts, data)] : []), signers: 2)
        return SolanaGuard.check(m, accounts: list, policy: policy, tokenOwners: [:])
    }
    // USDC in, SOL out as lamports: the output account is the program's id.
    let sol = try check([1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6])
    #expect(sol.ok, "\(sol.problems)")
    #expect(sol.checks.contains("JupiterZ fill: 15 USDC for 0.148288542 SOL → your wallet, as SOL. The balance simulation checks it."))
    // The maker only swaps: no SOL of the wallet's goes to it, so the signer doesn't keep it as an address money may go to.
    let (m, list) = try message(keys, [(4, [1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6], fill)], signers: 2)
    #expect(!SolanaGuard.refundsSponsor(m, accounts: list, owner: me, sponsor: maker))
    let (refund, refundList) = try message([maker, me, SolanaGuard.system], [(2, [1, 0], solTransfer(2_039_280))], signers: 2)
    #expect(SolanaGuard.refundsSponsor(refund, accounts: refundList, owner: me, sponsor: maker))
    // Into this wallet's own wSOL account: fine too.
    #expect(try check([1, 0, 2, 3, 10, 5, 7, 8, 9, 8, 6]).ok)
    // The output to the maker's account, «none» for a mint that isn't SOL, someone else as the taker, or another
    // instruction of the program: refused.
    #expect(try !check([1, 0, 2, 3, 5, 5, 7, 8, 9, 8, 6]).ok)
    #expect(try !check([1, 0, 2, 3, 4, 5, 9, 8, 7, 8, 6]).ok)
    #expect(try !check([0, 1, 3, 2, 4, 5, 7, 8, 9, 8, 6]).ok)
    #expect(try !check([1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6], data: [0, 1, 2, 3, 4, 5, 6, 7] + [UInt8](repeating: 1, count: 29)).ok)
    // What it gives drawn on another account of the wallet (its wSOL for a USDC fill), «none» for an input that isn't SOL,
    // or a second fill riding along: refused — the app's simulation watches only the swap's own accounts.
    #expect(try !check([1, 0, 10, 3, 4, 5, 7, 8, 9, 8, 6]).ok)
    #expect(try !check([1, 0, 4, 3, 4, 5, 7, 8, 9, 8, 6]).ok)
    #expect(try !check([1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6], twice: true).ok)
    // Without the maker as the named fee payer the two signatures are refused, as for any transaction.
    #expect(try !check([1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6], policy: SolanaPolicy(owner: me)).ok)
}

/// A JupiterZ order for Ondo's NVDAon, as lite-api.jup.ag/swap/v2/order built it on 2026-10-29 (3 USDC in), its taker and
/// the taker's two accounts put on `me`: beside the fill the maker has Ondo mint the stock against a signed price, inside a
/// Jupiter program's pair of calls, and USDC's mint comes from a lookup table.
private let ondoFill = "AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAIABhCWmpufqjVYZfnyuFyDIYJfGWS2mAfjxKCUSfgP6ocw/xJPu1CG1eT0myNTijJn+XIY+eWIRKQHl7jC8aQ1uVa2CeMxq5qhwAgmIW0MF4dLMwkxIHrBvr5c08/crA4Q6T4KDKkOmBBVt2cJe1e58QIGFNB0ELCh8y9LyeeJjoR4CihDMtHUfShf/Oa+osQ679KsykqKYBb4lOUWiWQGOHeiS8S88QqamOrvVmZOo1uOpWQDtUp3ZTx3MrWCN4rX5LRfSm4AXB93lixCTAA65IyZL1CfDcROhO+FoE99e2FdSYSAR+QmNK7fLerYNxa0XtOC1dfBbrPRu3kH56B66UwkzRhwOQPjN/vIpl7Xium7Iy3jagX5rfmT/XPNgYLV8+5Y/FEh+eXX45qjIynXZgTkY7cIE4pMYcB9TX1GrxEDaAMGRm/lIRcy/+ytunLDm+e8jOW7xfcSayxDmzpAAAAABMb8IPBQzPBVhNchHJ+M9Z7BR4W7FmoeKDDoEiAAAAAH8GPXUx0J5M4QhSMGkyrDXnCjhql+ffCiasaQs5lcKgr+HsLLby6mG8NIKPJ3FF1seUNQjRv5tY9hZNnovtSxSlhJ+3Kju+kf3FsOalf2PFoctFsgZ6btDKzTY5XIoQKMlyWPTiSJ8bs9ECkUjg2DC1oTmdr/EIQEjnvY2+n4WWEZw4aLgkz9+/ZC/96Me/cEcyrZNeKZHt0ZqF4FpEKRCAoACQMtDgAAAAAAAAoABQLAJwkADQ4AFRglEBkfFiEeHA8aGxBnE04Y8AmHP8DGLQAAAAAACwCBAQEgAAMMAANhACAAA/8tBPYALBDrpwKtr+L0PKxZlsR3sxtpnTz2K4pXv/Z97/PhqjZLzNF7QixOsnC+EoqocPwaNqtDy+2GtaTvWO+DHOYtxTEvldatk/POSSeVTe99NgEs4WarmsuZQRz+8QNnk3bNdj6uHSFTC6z1d1yZ2brP4QwZAAMiBwQCBggmHRoPHCQSFyUYERMjFBsgDDCAHIWtR465zhub09K8oEa6oMM1Kc3sCEPb9kYiMgAAAIRh1AAAAAAAtk7iagAAAAAPBgEJAQMaHQEBDgsBAAUYCQYlHAMdGiWoYLejXAoooMDGLQAAAAAAhGHUAAAAAAC0TuJqAAAAAAoAAAAADQ4AFRglEBkfFiEeHA8aGxDVL5mJVPNe6MDGLQAAAAAAATvS46ffe5EJgS8syMCyEUfC+/dSXfa1UwnJq4WTjUwjCg4KFh0UDBEXHBANBQQGBwEPFQ0SEwsJGw=="

@Test func jupiterZMakersSourceOndoStocksOnlyOnTheirOwnAccounts() throws {
    let usdcMint = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v", nvda = "gEGtLTPNQ7jcg25zTetkbmF7teoDLcrfTnQfmn2ondo"
    let maker = "B8ttfFCJRyJivDLn19Q6uvndVCssTwkokLAgz22vyo1Q"
    let myUSDC = try SPL.associatedAccount(owner: me, mint: usdcMint), myNVDA = try SPL.associatedAccount(owner: me, mint: nvda, program: SPL.token2022Program)
    let wire = try #require(Data(base64Encoded: ondoFill))
    let m = try SolanaMessage.parse(transaction: wire)
    // As the signer sees it: the lookup tables' entries unread.
    let accounts = m.staticKeys + m.lookups.flatMap { $0.writable + $0.readonly }.map { "entry \($0)" }
    func check(_ policy: SolanaPolicy) -> Verdict { SolanaGuard.check(m, accounts: accounts, policy: policy, tokenOwners: [myUSDC: me, myNVDA: me]) }
    let v = check(SolanaPolicy(owner: me, trustLookupTables: false, sponsor: maker))
    #expect(v.ok, "\(v.problems)")
    #expect(v.checks.contains { $0.hasPrefix("The market maker sources the coin itself") })
    // The prompt names the input by the wallet's own account for it, not by the lookup table's unread entry.
    #expect(v.checks.contains { $0.hasPrefix("JupiterZ fill: 3 USDC for 13918596 units of gEGtLT") }, "\(v.checks)")
    // The app's own check of what the fill swaps: USDC, named by a lookup table, proven by the taker's own account for it.
    #expect(Executor.fillSwaps(wire, from: usdcMint, to: nvda) && !Executor.fillSwaps(wire, from: nvda, to: usdcMint))
    #expect(!Executor.fillSwaps(wire, from: "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB", to: nvda))
    // The low-SOL path takes a gasless order without comparing prices: a JupiterZ fill still has to swap what was asked.
    #expect(Executor.sponsorable(router: "jupiterz", wire: wire, from: usdcMint, to: nvda))
    #expect(!Executor.sponsorable(router: "jupiterz", wire: wire, from: "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB", to: nvda))
    #expect(Executor.sponsorable(router: "metis", wire: wire, from: "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB", to: nvda))
    // A maker's step given the wallet, or one with no fill beside it: refused.
    let ondo = "XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm", sponsored = SolanaPolicy(owner: me, sponsor: deposit)
    let (given, givenList) = try message([deposit, me, ondo], [(2, [0, 1], [1])], signers: 2)
    #expect(SolanaGuard.check(given, accounts: givenList, policy: sponsored, tokenOwners: [:]).problems.first?.contains("given your wallet") == true)
    let (alone, aloneList) = try message([deposit, me, ondo], [(2, [0], [1])], signers: 2)
    #expect(SolanaGuard.check(alone, accounts: aloneList, policy: sponsored, tokenOwners: [:]).problems == ["A market maker's steps come without its one JupiterZ fill."])
    // With the wallet paying its own fee there's no maker: the same step is a program off the list.
    let (own, ownList) = try message([me, ondo], [(1, [], [1])])
    #expect(SolanaGuard.check(own, accounts: ownList, policy: SolanaPolicy(owner: me), tokenOwners: [:]).problems
        == ["Instruction 1: program \(ondo) is not on the allowed list."])
}

/// The maker's own steps beside a hand-made fill (accounts as jupiterZFillsPayOnlyThisWallet has them, USDC in, SOL out):
/// they pass on the maker's accounts only — never the fill's taker side, a token account the wallet holds, a second fill,
/// or SOL «back» to the maker from the wallet.
@Test func jupiterZMakerStepsKeepOffTheWallet() throws {
    let wsol = "So11111111111111111111111111111111111111112", usdcMint = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    let maker = deposit, z = SolanaGuard.jupiterZ, ondo = "XzTT4XB8m7sLD2xi6snefSasaswsKCxx5Tifjondogm"
    let myUSDC = try SPL.associatedAccount(owner: me, mint: usdcMint), myWSOL = try SPL.associatedAccount(owner: me, mint: wsol)
    let makerUSDC = try SPL.associatedAccount(owner: maker, mint: usdcMint), makerWSOL = try SPL.associatedAccount(owner: maker, mint: wsol)
    func le(_ n: UInt64) -> [UInt8] { withUnsafeBytes(of: n.littleEndian, Array.init) }
    let fill: [UInt8] = [0xa8, 0x60, 0xb7, 0xa3, 0x5c, 0x0a, 0x28, 0xa0] + le(15_000_000) + le(148_288_542) + le(1_793_192_203)
    let keys = [maker, me, myUSDC, makerUSDC, z, makerWSOL, SolanaGuard.system, usdcMint, SPL.tokenProgram, wsol, myWSOL, ondo]
    let fillIx = (program: 4, accounts: [1, 0, 2, 3, 4, 5, 7, 8, 9, 8, 6], data: fill)
    func check(_ ixs: [(program: Int, accounts: [Int], data: [UInt8])], owners: [String: String] = [:]) throws -> Verdict {
        let (m, list) = try message(keys, ixs, signers: 2)
        return SolanaGuard.check(m, accounts: list, policy: SolanaPolicy(owner: me, sponsor: maker), tokenOwners: owners)
    }
    // On the maker's own USDC account: passes.
    let ok = try check([(11, [0, 3], [1]), fillIx])
    #expect(ok.ok, "\(ok.problems)")
    // The fill's source account, though the app claimed nothing about it; a wSOL account the app says is the wallet's.
    #expect(try check([(11, [0, 2], [1]), fillIx]).problems.first?.contains("given your wallet") == true)
    #expect(try check([(11, [0, 10], [1]), fillIx], owners: [myWSOL: me]).problems.first?.contains("given your wallet") == true)
    // Two fills: the second is refused, and the maker's steps have no one fill to stand beside.
    #expect(try check([(11, [0, 3], [1]), fillIx, fillIx]).problems.contains("A market maker's steps come without its one JupiterZ fill."))
    // SOL from the wallet to the maker beside a fill: the maker fronted no rent, so it's a skim.
    #expect(try check([(6, [1, 0], solTransfer(2_039_280)), fillIx]).problems.contains { $0.contains("a JupiterZ fill takes no SOL from your wallet") })
}

@Test func jupiterLendAndDCAPayOnlyTheSignersOwnAccounts() throws {
    let owner = "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"
    func verdict(_ wire: Data) throws -> Verdict {
        let m = try SolanaMessage.parse(transaction: wire)
        return SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: owner, trustLookupTables: false), tokenOwners: [:])
    }
    for b64 in [jupiterLendDeposit, jupiterLendWithdraw, jupiterDCAOrder] {
        let v = try verdict(try #require(Data(base64Encoded: b64)))
        #expect(v.ok, "\(v.problems)")
    }
    // Each one's payee swapped for someone else's account: the fToken account of the deposit, the USDC account of the
    // withdrawal, the order's own USDC source.
    let usdcATA = try Base58.decode("5N3f1tj9v1vc5TUZ8S7mCAnVmjVKrfnzXWhxLaxyZAgt"), fTokenATA = try Base58.decode("8TQFpKF11utuu39gVXVv7aGahirPsf4y72XQFkUNYnoM")
    for (b64, key) in [(jupiterLendDeposit, fTokenATA), (jupiterLendWithdraw, usdcATA), (jupiterDCAOrder, usdcATA)] {
        var wire = try #require(Data(base64Encoded: b64))
        let at = try #require(wire.range(of: key))
        wire.replaceSubrange(at, with: Data(repeating: 9, count: 32))
        #expect(try !verdict(wire).ok)
    }
}

/// The prompt names what a Jupiter Lend deposit and a Jupiter DCA order take, read from the instruction (the 2026-11-13
/// review): the 1 USDC, and the 100 USDC in two swaps, of the transactions above.
@Test func jupiterLendDepositsAndDCAOrdersNameTheirAmounts() throws {
    func verdict(_ wire: Data) throws -> Verdict {
        let m = try SolanaMessage.parse(transaction: wire)
        return SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk", trustLookupTables: false), tokenOwners: [:])
    }
    let lend = try #require(Data(base64Encoded: jupiterLendDeposit)), order = try #require(Data(base64Encoded: jupiterDCAOrder))
    #expect(try verdict(lend).checks.contains("Jupiter Lend deposit of 1 USDC: the shares → your account. The balance simulation checks the amount."))
    #expect(try verdict(order).checks.contains("Jupiter DCA order of yours: 100 USDC → the order, 50 USDC a swap, and what it buys is yours."))
    // An order's opening asks afresh like a swap, whatever session is open; a Lend deposit doesn't (the 2026-11-13 review).
    #expect(try verdict(order).swaps && !verdict(lend).swaps)
    // u64.max deposits the whole balance, and a mint's number counts shares: neither reads as that many USDC.
    let kind = Data([0xf2, 0x23, 0xc6, 0x89, 0x52, 0xe1, 0xf2, 0xb6]), mintKind = Data([0x33, 0x39, 0xe1, 0x2f, 0xb6, 0x92, 0x89, 0xa6])
    var all = lend, mint = lend
    all.replaceSubrange(try #require(all.range(of: kind)).upperBound..<all.endIndex, with: Data(repeating: 0xff, count: 8))
    mint.replaceSubrange(try #require(mint.range(of: kind)), with: mintKind)
    #expect(try verdict(all).checks.contains { $0.hasPrefix("Jupiter Lend deposit of all your USDC: the shares → ") })
    #expect(try verdict(mint).checks.contains { $0.hasPrefix("Jupiter Lend deposit of USDC for 1000000 share units: the shares → ") })
    // Too short to hold its amounts (the instruction is the message's last: its length byte, then its data): refused.
    for (wire, keep) in [(lend, 8), (order, 24)] {
        let data = try #require(try SolanaMessage.parse(transaction: wire).instructions.last?.data.count)
        var short = wire.dropLast(data - keep)
        short[short.endIndex - keep - 1] = UInt8(keep)
        #expect(try !verdict(Data(short)).ok)
    }
}

/// A borrow and a repay on Kamino — the Backpack market's stocks, the main market's SOL — pass only on the owner's own
/// position there, the one the guard derives itself; the same instruction on anyone else's position, on the owner's
/// position on a market ihatecrypto doesn't use, or with an instruction ihatecrypto doesn't use, is refused.
@Test func kaminoLoansRunOnlyOnTheOwnersPosition() throws {
    let owner = "HAgk14JpMQLgt6rVgv7cBQFJWFto5Dqxi472uT3DKpqk"
    #expect(SolanaGuard.kaminoObligation(owner: owner, market: SolanaGuard.kaminoBackpackMarket) != SolanaGuard.kaminoObligation(owner: owner))
    let borrowV2: [UInt8] = [0xa1, 0x80, 0x8f, 0xf5, 0xab, 0xc7, 0xc2, 0x06], repayV2: [UInt8] = [0x74, 0xae, 0xd5, 0x4c, 0xb4, 0x35, 0xd2, 0x90]
    let repay: [UInt8] = [0x91, 0xb2, 0x0d, 0xe1, 0x4c, 0xf0, 0x93, 0x48], withdrawV2: [UInt8] = [0xeb, 0x34, 0x77, 0x98, 0x95, 0xc5, 0x14, 0x07]
    // A borrow pays account 8, a withdrawal account 9: the owner's own USDC account here, its amount after the discriminator.
    let usdc = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    let myUSDC = try SPL.associatedAccount(owner: owner, mint: usdc), theirUSDC = try SPL.associatedAccount(owner: me, mint: usdc)
    func verdict(_ discriminator: [UInt8], obligation: String, market: String, amount: UInt64 = 1_500_000, payTo: String? = nil) throws -> Verdict {
        let pays: Int? = discriminator == borrowV2 ? 8 : discriminator == withdrawV2 ? 9 : nil
        let filler = (3..<(pays ?? 3)).map { _ in SolanaInstruction.Account(pubkey: SolanaGuard.kaminoLend, isSigner: false, isWritable: false) }
        let ix = SolanaInstruction(program: SolanaGuard.kaminoLend, accounts: [
            .init(pubkey: owner, isSigner: true, isWritable: false), .init(pubkey: obligation, isSigner: false, isWritable: true),
            .init(pubkey: market, isSigner: false, isWritable: false),
        ] + filler + (pays == nil ? [] : [.init(pubkey: payTo ?? myUSDC, isSigner: false, isWritable: true)]),
        data: Data(discriminator) + withUnsafeBytes(of: amount.littleEndian) { Data($0) })
        let wire = SolanaTransaction.unsigned(try SolanaTransaction.compileMessage([ix], payer: owner, blockhash: deposit))
        let m = try SolanaMessage.parse(transaction: wire)
        return SolanaGuard.check(m, accounts: m.staticKeys, policy: SolanaPolicy(owner: owner, trustLookupTables: false),
                                 tokenOwners: [myUSDC: owner, theirUSDC: me])
    }
    // Kamino's «Jito» market: a real one, not ihatecrypto's.
    let elsewhere = try #require(SolanaGuard.kaminoObligation(owner: owner, market: "H6rHXmXoCQvq8Ue81MqNh7ow5ysPa1dSozwW3PU1dDH6"))
    for market in SolanaGuard.kaminoMarkets {
        let mine = try #require(SolanaGuard.kaminoObligation(owner: owner, market: market))
        for d in [borrowV2, repayV2, repay] {
            let ok = try verdict(d, obligation: mine, market: market)
            #expect(ok.ok, "\(ok.problems)")
            // Someone else's debt, or another wallet's position: refused.
            let other = try #require(SolanaGuard.kaminoObligation(owner: me, market: market))
            #expect(try !verdict(d, obligation: other, market: market).ok)
            #expect(try !verdict(d, obligation: elsewhere, market: market).ok)
        }
        // A flash loan on the same position: not an instruction ihatecrypto uses.
        #expect(try !verdict([0x87, 0xe7, 0x34, 0xa7, 0x07, 0x34, 0xd4, 0xc1], obligation: mine, market: market).ok)
        // The prompt says how much a borrow or a withdrawal pays, read from the instruction, and it pays only the owner.
        let borrowed = try verdict(borrowV2, obligation: mine, market: market)
        #expect(borrowed.checks.contains("Kamino lends 1.5 USDC → your account, owed back to Kamino."), "\(borrowed.checks)")
        let out = try verdict(withdrawV2, obligation: mine, market: market, amount: 2_000_000)
        #expect(out.ok, "\(out.problems)")
        #expect(out.checks.contains { $0.hasPrefix("Kamino withdrawal: up to 2 USDC") })
        for d in [borrowV2, withdrawV2] { #expect(try !verdict(d, obligation: mine, market: market, payTo: theirUSDC).ok) }
    }
}

/// Research E-1 (2026-11-05): a program outside the list can hand the wallet to itself (Assign) or give it data (Allocate),
/// and make someone else the owner, delegate or close authority of a token account, while no balance moves (SlowMist,
/// December 2025). The simulation's jsonParsed accounts show it. A spam account's stranger close authority from before is
/// not a change, a smaller allowance for the same delegate isn't either, and an account that closes has no rights left.
@Test func rightsTheSimulationShowsChangingAreRefused() throws {
    let usdc = deposit
    func wallet(program: String = SolanaGuard.system, data: Int = 0, space: Bool = true) -> Any {
        var a: [String: Any] = ["lamports": 1_000_000_000, "owner": program, "executable": false,
                                "data": [Data(count: data).base64EncodedString(), "base64"]]
        if space { a["space"] = data }
        return a
    }
    func token(owner: String = me, delegate: String? = nil, delegated: String = "0", close: String? = nil) -> Any {
        var info: [String: Any] = ["mint": "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v", "owner": owner, "state": "initialized", "isNative": false,
                                   "tokenAmount": ["amount": "5000000", "decimals": 6, "uiAmountString": "5"]]
        if let delegate { info["delegate"] = delegate; info["delegatedAmount"] = ["amount": delegated, "decimals": 6, "uiAmountString": delegated] }
        if let close { info["closeAuthority"] = close }
        return ["lamports": 2_039_280, "owner": "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA", "executable": false, "space": 165,
                "data": ["program": "spl-token", "space": 165, "parsed": ["type": "account", "info": info]]]
    }
    func problems(wallet w: Any = wallet(), before: Any = token(), after: Any = token()) throws -> [String] {
        var now: [String: SolanaAccountRights] = [:]
        now[me] = SolanaRPC.rights(w)
        now[usdc] = SolanaRPC.rights(after)
        return SolanaGuard.rightsProblems(owner: me, before: [usdc: try #require(SolanaRPC.rights(before))], after: now, names: [usdc: "USDC"])
    }
    #expect(try problems().isEmpty)
    // The wallet: handed to a program, or given data (read from the data itself when the node doesn't say «space»).
    #expect(try problems(wallet: wallet(program: unknownProgram)) == ["Your wallet would be handed to the program \(unknownProgram): from then on that program, not your key, decides what leaves it."])
    #expect(try problems(wallet: wallet(data: 8)) == ["Your wallet would get 8 bytes of data and could no longer pay Solana's fee."])
    #expect(try problems(wallet: wallet(data: 8, space: false)).count == 1)
    // A token account: a new delegate, a bigger allowance, another owner, a new close authority.
    #expect(try problems(after: token(delegate: scam, delegated: "1000000")) == ["\(scam) could spend your USDC."])
    #expect(try problems(before: token(delegate: scam, delegated: "5"), after: token(delegate: scam, delegated: "9")).count == 1)
    #expect(try problems(before: token(delegate: me, delegated: "5"), after: token(delegate: scam, delegated: "5")).count == 1)
    #expect(try problems(after: token(owner: scam)) == ["Your USDC account would belong to \(scam)."])
    #expect(try problems(after: token(close: scam)) == ["\(scam) could close your USDC account and take its rent."])
    // Not a change: the same delegate with less left, a revoke, a stranger's close authority from the start, the
    // wallet's own authority, an account the transaction closes (the node answers null).
    #expect(try problems(before: token(delegate: scam, delegated: "5"), after: token(delegate: scam, delegated: "3")).isEmpty)
    #expect(try problems(before: token(delegate: scam, delegated: "5"), after: token()).isEmpty)
    #expect(try problems(before: token(close: scam), after: token(close: scam)).isEmpty)
    #expect(try problems(after: token(close: me)).isEmpty)
    #expect(try problems(after: NSNull()).isEmpty)
    // A token account the transaction opens for the wallet starts with no one else's rights: a delegate or a close
    // authority on it would take every later deposit. Opened plainly, it passes.
    let opened = "NewTokenAccount11111111111111111111111111111"
    func open(_ account: Any) -> [String] {
        SolanaGuard.rightsProblems(owner: me, before: [:], after: [me: SolanaRPC.rights(wallet())!, opened: SolanaRPC.rights(account)!], names: [:])
    }
    #expect(open(token()).isEmpty)
    #expect(open(token(delegate: scam, delegated: "18446744073709551615")) == ["\(scam) could spend your tokens in NewT…1111."])
    #expect(open(token(close: scam)).count == 1)
    #expect(open(token(owner: scam, delegate: scam, delegated: "1")).isEmpty)   // someone else's account: not the wallet's rights

    // What the browser watches: the accounts the transaction may write, by the header's readonly counts and the lookup
    // tables' writable entries. A read-only one can't change.
    let ix = SolanaInstruction(program: SPL.tokenProgram, accounts: [.init(pubkey: me, isSigner: true, isWritable: true),
                                                                     .init(pubkey: usdc, isSigner: false, isWritable: true),
                                                                     .init(pubkey: SolanaGuard.system, isSigner: false, isWritable: false)], data: Data())
    let m = try SolanaMessage.parse(transaction: SolanaTransaction.unsigned(try SolanaTransaction.compileMessage([ix], payer: me, blockhash: usdc)))
    #expect(Set(m.writable(m.staticKeys)) == [me, usdc])
}

/// Research E-4: what's signed is simulated again after Sign. More than 1 % more of anything leaving, or something leaving
/// that didn't, stops it; less leaving, or less arriving (the transaction's own minimum holds that), doesn't.
@Test func aSecondSimulationMayNotTakeMoreThanTheWindowShowed() {
    let shown: [String: Decimal] = ["usdc": -5, "sol": Decimal(string: "-0.001")!, "jup": 10]
    let names = ["usdc": "USDC"]
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: shown) == nil)
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: ["usdc": Decimal(string: "-5.04")!, "sol": Decimal(string: "-0.001")!, "jup": 9]) == nil)
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: ["usdc": -4, "sol": Decimal(string: "-0.001")!]) == nil)
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: ["usdc": Decimal(string: "-5.1")!], names: names) == "more USDC would leave than the window showed")
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: ["usdc": -5, "bonk": -1]) == "bonk would leave too, which the window didn't show")
    #expect(SimulationDrift.outflowsGrew(shown: shown, now: ["usdc": -5, "jup": -1]) != nil)
}

/// An MPP service's deposit through NEAR Intents: bound by 1Click to the service's recipient, exact amount and refund
/// address, and never more than 1Click's own quote takes (the rest would go back to the service as a refund).
@Test func anMPPChargeDepositIsBoundAndAtOneClicksPrice() {
    let refund = "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266", base = "nep141:base-0x833589fcd6edb6e08f4c7c32d4f71b54bda02913.omft.near"
    let bound = ["recipient": "merchant.near", "refundTo": refund.lowercased(), "originAsset": base, "destinationAsset": "nep141:usdc.near",
                 "amount": "1000000", "swapType": "EXACT_OUTPUT", "quoteAmountIn": "1005000"]
    func check(_ b: [String: String], deposit: UInt64 = 1_010_000, destination: String? = "nep141:usdc.near") -> Verdict {
        DepositGuard.charge(bound: b, recipient: "merchant.near", refundTo: refund, origin: base, destination: destination, amountOut: "1000000", deposit: deposit)
    }
    #expect(check(bound).ok)
    #expect(check(bound, destination: nil).ok)
    #expect(!check(bound, deposit: 2_000_000).ok)                         // padded: the extra goes back to the service
    #expect(!check(bound.merging(["recipient": "attacker.near"]) { $1 }).ok)
    #expect(!check(bound.merging(["amount": "900000"]) { $1 }).ok)
    #expect(!check(bound.merging(["swapType": "EXACT_INPUT"]) { $1 }).ok)
    #expect(!check(bound.merging(["destinationAsset": "nep141:other.near"]) { $1 }).ok)
    var unpriced = bound
    unpriced["quoteAmountIn"] = nil
    #expect(!check(unpriced).ok)
    // Under 1Click's minimum, or after its quote ran out, it would only be refunded — to the service.
    #expect(!check(bound.merging(["quoteMinAmountIn": "1015000"]) { $1 }).ok)
    #expect(check(bound.merging(["quoteMinAmountIn": "1004000", "deadline": "2099-01-01T00:00:00.000Z"]) { $1 }).ok)
    #expect(!check(bound.merging(["deadline": "2020-01-01T00:00:00.000Z"]) { $1 }).ok)
}

@Test func aPrivateMoveGoesOnlyWhereOneClickHoldsItConfidential() {
    #expect(DepositGuard.confidential(bound: ["confidentiality": "basic"]).ok)
    #expect(!DepositGuard.confidential(bound: ["confidentiality": "public"]).ok)
    #expect(!DepositGuard.confidential(bound: [:]).ok)
}

@Test func tradingRulesAskOnEveryChangeAndOldLimitsStillDecode() throws {
    let old = TradingRules(riskPct: 2, openRiskPct: 6, minRewardRisk: Decimal(string: "1.5")!, leverage: 5, overLimit: "block")
    #expect(old.changes(from: old).isEmpty)
    var lower = old
    lower.leverage = 3
    #expect(lower.changes(from: old) == ["leverage up to 3× (was 5×)"])                 // lowered asks too
    var free = old
    (free.riskPct, free.openRiskPct, free.overLimit) = (TradingRules.noLimit, TradingRules.noLimit, "ask")
    #expect(free.changes(from: old) == ["risk per trade no limit (was 2%)", "all positions together no limit (was 6%)", "over a limit: ask me (was block the plan)"])
    #expect(old.changes(from: nil).count == 5)                                           // first save names every line
    #expect(free.problem == nil)
    var bad = old
    bad.leverage = 51
    #expect(bad.problem != nil)
    bad = old
    bad.openRiskPct = 1
    #expect(bad.problem != nil)
    // Limits the signer saved before trading rules decode with none, and the app's default 5× cap.
    let saved = try JSONEncoder().encode(SignerLimits.standard)
    #expect(!String(decoding: saved, as: UTF8.self).contains("trading"))
    let back = try JSONDecoder().decode(SignerLimits.self, from: saved)
    #expect(back.trading == nil && back.leverageCap == 5 && back.problem == nil)
}

/// Jupiter's cancel of an order selling SOL names no account to pay back (the program's id, Anchor's «none»): the SOL goes
/// to the maker. It passes only with this wallet the signer and the maker, and only for SOL (2026-12-07: the guard stopped
/// the live cancel of a 0.07 SOL order). Accounts as Jupiter built it: signer, maker, order, reserve, back, mint, token
/// program, event authority, program.
@Test func jupiterLimitCancelOfASOLOrderPaysTheWallet() throws {
    let wsol = "So11111111111111111111111111111111111111112", usdcMint = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    let order = "11111111111111111111111111111112", reserve = "11111111111111111111111111111113", events = "11111111111111111111111111111114"
    let cancel: [UInt8] = [0x5f, 0x81, 0xed, 0xf0, 0x08, 0x31, 0xdf, 0x84]
    func check(_ keys: [String]) throws -> Verdict {
        let (m, list) = try message(keys, [(4, [0, 0, 1, 2, 4, 5, 6, 7, 4], cancel)])
        return SolanaGuard.check(m, accounts: list, policy: SolanaPolicy(owner: me), tokenOwners: [:])
    }
    let sol = try check([me, order, reserve, "ComputeBudget111111111111111111111111111111", SolanaGuard.jupiterLimit, wsol, SPL.tokenProgram, events])
    #expect(sol.ok, "\(sol.problems)")
    #expect(sol.checks.contains("Closes your Jupiter limit order: what's left comes back to your wallet as SOL."))
    // Someone else's order (another maker), or a coin other than SOL with nowhere named to pay back: refused.
    #expect(try !check([deposit, order, reserve, "ComputeBudget111111111111111111111111111111", SolanaGuard.jupiterLimit, wsol, SPL.tokenProgram, events]).ok)
    #expect(try !check([me, order, reserve, "ComputeBudget111111111111111111111111111111", SolanaGuard.jupiterLimit, usdcMint, SPL.tokenProgram, events]).ok)
}

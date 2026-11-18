@testable import EVMChain
import Foundation
import SignerAPI
import Testing
import WalletCore

// The 2026-11-15 review (the third pass): what the signer reads of an EVM call, and where that reading holds.

private let me = "0x1111111111111111111111111111111111111111", other = "0x2222222222222222222222222222222222222222"
private let dead = "0x000000000000000000000000000000000000dEaD"
private func word(_ n: Decimal) throws -> Data { try ABI.word(n) }

/// Coins that go into a v4 swap are spent: the automation wallet's budget counts them (so a person is asked), as it
/// does for a v2 swap of the coin. Counted as «coming back», its ETH went into a v4 swap for dust with no one asked.
@Test func coinsIntoAV4SwapAreSpent() throws {
    let router = try #require(UniswapV4.on(8453)).router, weth = try #require(UniswapV2.on(8453)).weth
    let key = UniswapV4.PoolKey(currency0: UniswapV4.native, currency1: EVMRPC.baseUSDC, fee: 3000, tickSpacing: 60, hooks: UniswapV4.native)
    // One unit out for a thousand in: nothing in the call holds its rate.
    let swap = EVMCall.decode(try UniswapV4.execute(key, zeroForOne: true, amountIn: 1_000, amountOutMinimum: 1, deadline: 9_999_999_999))
    guard case .v4Swap = swap else { Issue.record("not read as a v4 swap"); return }
    // Its router isn't a payee (the swap pays the caller), and the coins are spent all the same.
    #expect(swap.returnsCoins(to: router, value: 1_000, chainId: 8453))
    #expect(swap.spendsCoins(to: router, value: 1_000, chainId: 8453))
    #expect(!swap.spendsCoins(to: router, value: 0, chainId: 8453))
    // A wrap by the network's own WETH keeps its worth; at another contract the coins are gone.
    #expect(!EVMCall.wrap.spendsCoins(to: weth, value: 5, chainId: 8453))
    #expect(EVMCall.wrap.spendsCoins(to: other, value: 5, chainId: 8453))
    #expect(EVMCall.plain.spendsCoins(to: other, value: 5, chainId: 8453))
    // A v2 swap of the coin was counted before and still is.
    let v2 = EVMCall.decode(try #require(Data(hex: "7ff36ab5")) + ABI.uint(1) + ABI.uint(128) + (try ABI.address(me)) + ABI.uint(9_999_999_999)
        + ABI.uint(2) + (try ABI.address(weth)) + (try ABI.address(EVMRPC.baseUSDC)))
    let v2Router = try #require(UniswapV2.on(8453)).router
    #expect(v2.swaps && v2.spendsCoins(to: v2Router, value: 5, chainId: 8453))
}

/// Safe's execTransaction is a multisig's move only at a multisig this wallet signs for. At any other address it is that
/// contract's own call: asked about each time, and not named «the multisig's signed move».
@Test func aMultisigsMoveIsReadOnlyAtAKnownMultisig() throws {
    let page = "0x" + String(repeating: "c0", count: 20)
    let exec = try Safe.Move(chainId: 8453, safe: page, to: dead, value: 0, data: Data(), nonce: 0).exec([])
    let call = EVMCall.decode(exec)
    guard case .multisigExec = call else { Issue.record("not read as execTransaction"); return }
    // Unknown: the contract is asked about as a call, by default.
    #expect(call.unreadTarget(to: page, chainId: 8453) == page)
    #expect(call.unreadTarget(to: page, chainId: 8453, site: true) == page)
    #expect(call.asked(to: page, value: 0, chainId: 8453).call == page)
    let unknown = call.summary(chainId: 8453, to: page, value: 0)
    #expect(unknown == "call the contract 0xc0c0…c0c0 on Base, which the signer doesn't know as a multisig of yours, with what reads as a multisig's move: send 0 ETH to 0x0000…dead on Base")
    // Known: read as before.
    #expect(call.unreadTarget(to: page, chainId: 8453, multisig: true) == nil)
    #expect(call.asked(to: page, value: 0, chainId: 8453, multisig: true).call == nil)
    #expect(call.summary(chainId: 8453, to: page, value: 0, multisig: true) == "carry out the multisig 0xc0c0…c0c0's signed move: send 0 ETH to 0x0000…dead on Base")
    // What it would pay is asked about either way.
    let pays = EVMCall.decode(try Safe.Move(chainId: 8453, safe: page, to: EVMRPC.baseUSDC, value: 0, data: try ERC20.transfer(to: other, amount: 5), nonce: 0).exec([]))
    #expect(pays.asked(to: page, value: 0, chainId: 8453).paid == [other])
    #expect(pays.asked(to: page, value: 0, chainId: 8453, multisig: true).paid == [other])
}

/// A multisig's move inside a multisig's move, level after level, is read one level deep: it ran the signer out of
/// stack before any check. The outer one is refused as a call into a contract (Safe.execRefusal).
@Test func aNestedMultisigMoveIsReadOneLevelDeep() throws {
    let safe = "0x" + String(repeating: "ab", count: 20)
    var data = Data()
    for _ in 0..<3_000 { data = try Safe.Move(chainId: 8453, safe: safe, to: other, value: 0, data: data, nonce: 0).exec([]) }
    let call = EVMCall.decode(data)
    guard case .multisigExec(_, _, let inner, _) = call else { Issue.record("not read as execTransaction"); return }
    #expect(EVMCall.inner(inner) == .contract(selector: "0x6a761202"))
    #expect(call.payees(to: safe, value: 0, chainId: 8453).isEmpty)
    #expect(call.summary(chainId: 8453, to: safe, value: 0, multisig: true) == "carry out the multisig 0xabab…abab's signed move: call the contract 0x2222…2222 on Base")
    #expect(EVMCall.targetRefusal(to: safe, data: data, sender: me) != nil)
}

/// A call that takes a right back is read as one only exactly as long as it is. With anything after it, it is the
/// contract's own call and asked about. One that gives a right is read with any tail, so it's still refused.
@Test func aRevokeIsReadOnlyAtItsExactLength() throws {
    let tail = ABI.uint(7)
    func call(_ selector: String, _ second: UInt64) throws -> Data { try #require(Data(hex: selector)) + (try ABI.address(other)) + ABI.uint(second) }
    // setApprovalForAll, Aave's approveDelegation, Morpho's setAuthorization, Compound's allow, ERC-6909's setOperator.
    for selector in ["a22cb465", "c04a8a10", "eecea000", "110496e5", "558a7297"] {
        let revoke = try call(selector, 0), grant = try call(selector, 1)
        #expect(EVMCall.decode(revoke).unreadTarget(to: dead, chainId: 8453) == nil, "\(selector)")
        #expect(EVMCall.decode(revoke + tail) == .contract(selector: "0x" + selector), "\(selector)")
        #expect(EVMCall.decode(revoke + tail).unreadTarget(to: dead, chainId: 8453) == dead.lowercased(), "\(selector)")
        #expect(EVMCall.decode(grant).refusal(sender: me) != nil && EVMCall.decode(grant + tail).refusal(sender: me) != nil, "\(selector)")
    }
    // increaseAllowance of nothing.
    for selector in ["39509351", "d73dd623"] {
        let zero = try call(selector, 0), some = try call(selector, 5)
        #expect(EVMCall.decode(zero) != .contract(selector: "0x" + selector), "\(selector)")
        #expect(EVMCall.decode(zero + tail) == .contract(selector: "0x" + selector), "\(selector)")
        // An amount with a tail is still an approval: its spender is asked about.
        #expect(EVMCall.decode(some + tail).payees(to: EVMRPC.baseUSDC, value: 0, chainId: 8453) == [other], "\(selector)")
    }
    // approve of nothing with a tail is refused, not asked about as a call: on an NFT (ERC-721 shares the selector) the
    // same bytes hand token 0 to the spender, who stays a payee.
    let zero = try call("095ea7b3", 0)
    #expect(EVMCall.targetRefusal(to: dead, data: zero, sender: me) == nil)
    #expect(EVMCall.targetRefusal(to: dead, data: zero + tail, sender: me) != nil)
    #expect(EVMCall.decode(zero + tail).payees(to: dead, value: 0, chainId: 8453) == [other])
    #expect(EVMCall.targetRefusal(to: dead, data: try call("095ea7b3", 5) + tail, sender: me) == nil)
    // An unlimited one with a tail is still refused.
    let unlimited = try #require(Data(hex: "095ea7b3")) + (try ABI.address(other)) + Data(repeating: 0xff, count: 32) + tail
    #expect(EVMCall.decode(unlimited).refusal(sender: me) != nil)
}

/// A call read by its protocol's selector is that protocol's only at its own contract. A Uniswap swap sent to Relay's
/// approval proxy (a known spender) was taken for Uniswap's: a page's was never asked about, and the prompt said
/// «on Uniswap».
@Test func aProtocolsCallIsItsOwnOnlyAtItsOwnContract() throws {
    let router = try #require(UniswapV3.on(8453)).router, pool = try #require(AaveV3.markets.first { $0.rpc.chainId == 8453 }).pool
    let proxy = try #require(Permit3009.relayProxies.first)
    // exactInputSingle((tokenIn, tokenOut, fee, recipient, amountIn, amountOutMinimum, sqrtPriceLimitX96)).
    let swapData = try #require(Data(hex: "04e45aaf")) + (try ABI.address(EVMRPC.baseUSDC)) + (try ABI.address(dead)) + ABI.uint(500) + (try ABI.address(me))
        + ABI.uint(5_000_000) + ABI.uint(4) + ABI.uint(0)
    let swap = EVMCall.decode(swapData)
    #expect(swap.swaps)
    #expect(swap.unreadTarget(to: router, chainId: 8453) == nil && swap.unreadTarget(to: router, chainId: 8453, site: true) == nil)
    for site in [false, true] {
        #expect(swap.unreadTarget(to: proxy, chainId: 8453, site: site) == proxy)
        #expect(swap.unreadTarget(to: RelayMulticallPermit.depository, chainId: 8453, site: site) == RelayMulticallPermit.depository.lowercased())
        // Another protocol's own contract isn't Uniswap's either.
        #expect(swap.unreadTarget(to: pool, chainId: 8453, site: site) == pool.lowercased())
    }
    #expect(swap.summary(chainId: 8453, to: router, value: 0).hasPrefix("swap 5 USDC for at least "))
    #expect(swap.summary(chainId: 8453, to: proxy, value: 0) == "call the contract 0xccc8…15be on Base" || swap.summary(chainId: 8453, to: proxy, value: 0) == "call the contract 0x5567…2e58 on Base")
    // Aave's supply at its pool, and at Uniswap's router.
    let supply = EVMCall.decode(try #require(Data(hex: "617ba037")) + (try ABI.address(EVMRPC.baseUSDC)) + ABI.uint(5) + (try ABI.address(me)) + ABI.uint(0))
    #expect(supply.unreadTarget(to: pool, chainId: 8453) == nil && supply.unreadTarget(to: router, chainId: 8453) == router.lowercased())
    // Every kind has its own contract on a network where ihatecrypto uses it.
    let v4 = try #require(UniswapV4.on(8453))
    #expect(EVMCall.permit2Approve(token: EVMRPC.baseUSDC, spender: v4.router, amount: ABI.uint(5), expiration: 0).unreadTarget(to: UniswapV4.permit2, chainId: 8453) == nil)
    #expect(EVMCall.claim(recipients: [me]).unreadTarget(to: Merkl.distributor, chainId: 8453) == nil)
    #expect(EVMCall.cctpBurn(recipient: me, domain: 0, amount: ABI.uint(5)).unreadTarget(to: CCTP.tokenMessenger, chainId: 8453) == nil)
    #expect(EVMCall.swap(recipient: me).unreadTarget(to: Tempo.exchange, chainId: EVMRPC.tempo.chainId) == nil)
    #expect(EVMCall.swap(recipient: me).unreadTarget(to: Tempo.exchange, chainId: 8453) == Tempo.exchange.lowercased())
    // A page's unread call to a proxy is asked about, ihatecrypto's own isn't (as before).
    let unread = EVMCall.contract(selector: "0xdeadbeef")
    #expect(unread.unreadTarget(to: proxy, chainId: 8453, site: true) == proxy && unread.unreadTarget(to: proxy, chainId: 8453) == nil)
}

/// An «exact» allowance of a trillion dollars or more is unlimited in all but name: 2⁹⁶ − 1 units of a 6-decimal
/// dollar is under the 2⁹⁶ line and was «let … spend exactly 79228162514264337593543.950335 USDC».
@Test func aTrillionDollarAllowanceIsUnlimited() throws {
    let router = try #require(UniswapV3.on(8453)).router
    let most = Data(count: 20) + Data(repeating: 0xff, count: 12)   // 2⁹⁶ − 1
    func approve(_ amount: Data) throws -> Data { try #require(Data(hex: "095ea7b3")) + (try ABI.address(router)) + amount }
    #expect(EVMCall.decode(try approve(most)).refusal(sender: me) == nil)   // under the general line
    #expect(EVMCall.targetRefusal(to: EVMRPC.baseUSDC, data: try approve(most), sender: me) != nil)
    #expect(EVMCall.targetRefusal(to: EVMRPC.baseUSDC, data: try approve(try word(Decimal(string: "1000000000000000000")!)), sender: me) != nil)   // a trillion
    #expect(EVMCall.targetRefusal(to: EVMRPC.baseUSDC, data: try approve(try word(Decimal(string: "999999999999999999")!)), sender: me) == nil)
    #expect(EVMCall.targetRefusal(to: EVMRPC.baseUSDC, data: try approve(ABI.uint(5_000_000)), sender: me) == nil)
    // increaseAllowance and Permit2's approve of a dollar are held to the same line.
    let more = try #require(Data(hex: "39509351")) + (try ABI.address(router)) + most
    #expect(EVMCall.targetRefusal(to: EVMRPC.baseUSDC, data: more, sender: me) != nil)
    let v4 = try #require(UniswapV4.on(8453))
    let permit2 = try UniswapV4.permit2Approve(token: EVMRPC.baseUSDC, spender: v4.router, amount: Decimal(string: "79228162514264337593543950335")!, expiration: 1)
    #expect(EVMCall.targetRefusal(to: UniswapV4.permit2, data: permit2, sender: me) != nil)
    // BNB Chain's dollar has 18 decimals: a trillion of it is past the general line already, a billion isn't refused.
    #expect(EVMCall.targetRefusal(to: EVMRPC.bnbUSDC, data: try approve(try word(Decimal(string: "1000000000000000000000000000")!)), sender: me) == nil)
    // Tether on the networks ihatecrypto moves it across, and Tempo's dollars: six decimals too.
    let usdt = try #require(USDT0.on(1)).token, path = try #require(Tempo.stables["PATHUSD"])
    #expect(EVMCall.targetRefusal(to: usdt, data: try approve(most), sender: me) != nil)
    #expect(EVMCall.targetRefusal(to: path, data: try approve(most), sender: me) != nil)
    #expect(EVMCall.targetRefusal(to: usdt, data: try approve(ABI.uint(5_000_000)), sender: me) == nil)
    // A token whose decimals the signer doesn't know keeps the general line only.
    #expect(EVMCall.targetRefusal(to: dead, data: try approve(most), sender: me) == nil)
}

/// The prompt for a multisig's move names the multisig whole: it is what says whose money moves.
@Test func aMultisigsMovePromptNamesItWhole() throws {
    let safe = "0x" + String(repeating: "ab", count: 20)
    let move = Safe.Move(chainId: 8453, safe: safe, to: dead, value: 1, data: Data(), nonce: 0)
    #expect(move.summary.hasSuffix(" from the multisig " + safe))
}

/// Under a swap's card only a swap (or a swap contract's unread call) goes beside the right given for it. Any call to
/// that spender passed before: a deposit into a pool went as «fits the card» of a swap (found porting the card to Windows).
@Test func aSwapsCardCoversOnlyASwapBesideItsRight() throws {
    let usdc = EVMRPC.baseUSDC, pool = try #require(AaveV3.markets.first { $0.rpc.chainId == 8453 }).pool
    let router = try #require(UniswapV3.on(8453)).router
    func held(_ calls: [(String, UInt64, Data)]) -> String? {
        var flows: [(asset: String, units: Decimal, to: String?)] = []
        return EVMCall.cardFlows(8453, calls.map { (to: $0.0, value: $0.1, data: $0.2) }, payee: nil, owner: me, order: { _ in nil }, into: &flows)
    }
    let supply = try #require(Data(hex: "617ba037")) + (try ABI.address(usdc)) + ABI.uint(1_000_000) + (try ABI.address(me)) + ABI.uint(0)
    #expect(held([(usdc, 0, try ERC20.approve(spender: pool, units: 1_000_000)), (pool, 0, supply)]) == "a call the card doesn't make goes with it.")
    let swap = try UniswapV3.exactInput(path: Data(count: 43), recipient: me, amountIn: 1_000_000, amountOutMinimum: 1)
    #expect(held([(usdc, 0, try ERC20.approve(spender: router, units: 1_000_000)), (router, 0, swap)]) == nil)
    // A router's call the signer can't read isn't a swap's either, and a v4 swap it does read goes through Permit2's right.
    #expect(held([(usdc, 0, try ERC20.approve(spender: router, units: 1_000_000)), (router, 0, try #require(Data(hex: "deadbeef")) + Data(count: 64))]) != nil)
    let v4 = try #require(UniswapV4.on(8453)).router
    let key = UniswapV4.PoolKey(currency0: "0x4200000000000000000000000000000000000006", currency1: usdc, fee: 3000, tickSpacing: 60, hooks: UniswapV4.native)
    let v4Swap = try UniswapV4.execute(key, zeroForOne: false, amountIn: 1_000_000, amountOutMinimum: 1, deadline: 9_999_999_999)
    #expect(EVMCall.decode(v4Swap).swaps)
    #expect(held([(usdc, 0, try ERC20.approve(spender: UniswapV4.permit2, units: 1_000_000)),
                  (UniswapV4.permit2, 0, try UniswapV4.permit2Approve(token: usdc, spender: v4, amount: 1_000_000, expiration: 1)), (v4, 0, v4Swap)]) == nil)
    // Relay's proxy runs a call the signer can't read: still a swap's, beside its right.
    let proxy = try #require(Permit3009.relayProxies.first)
    #expect(held([(usdc, 0, try ERC20.approve(spender: proxy, units: 1_000_000)), (proxy, 0, try #require(Data(hex: "f9e4bab4")) + Data(count: 64))]) == nil)
}

/// A card's limit is a plain number, the whole text of it: «12abc» was read as 12.
@Test func aCardsLimitIsAPlainNumber() {
    func cap(_ units: String) -> String? { SignerCap(asset: "native", units: units, payee: nil, card: "?").refusal([("native", 1, nil)]) }
    #expect(cap("12") == nil && cap("12.5") == nil)
    for bad in ["12abc", "0x10", "1_000", "1e6", "", "1.2.3", "-5", " 5"] { #expect(cap(bad)?.contains("isn't a number") == true, "\(bad)") }
}

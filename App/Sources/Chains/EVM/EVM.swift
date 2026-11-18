import Foundation
import P256K
import WalletCore

/// Recursive Length Prefix, Ethereum's serialization.
public indirect enum RLP: Sendable {
    case bytes(Data)
    case list([RLP])

    /// Integers are big-endian with no leading zeros; zero is the empty string.
    public static func uint(_ n: UInt64) -> RLP {
        var be = withUnsafeBytes(of: n.bigEndian) { Data($0) }
        while be.first == 0 { be.removeFirst() }
        return .bytes(be)
    }

    public static func uint(bigEndian bytes: Data) -> RLP {
        var b = bytes
        while b.first == 0 { b.removeFirst() }
        return .bytes(b)
    }

    public var encoded: Data {
        switch self {
        case .bytes(let d):
            if d.count == 1, d[d.startIndex] < 0x80 { return d }
            return Self.header(d.count, short: 0x80, long: 0xb7) + d
        case .list(let items):
            let body = items.reduce(Data()) { $0 + $1.encoded }
            return Self.header(body.count, short: 0xc0, long: 0xf7) + body
        }
    }

    static func header(_ length: Int, short: UInt8, long: UInt8) -> Data {
        if length < 56 { return Data([short + UInt8(length)]) }
        var be = withUnsafeBytes(of: UInt64(length).bigEndian) { Data($0) }
        while be.first == 0 { be.removeFirst() }
        return Data([long + UInt8(be.count)]) + be
    }
}

/// EIP-1559 (type 2) transaction; with `authorizations`, EIP-7702's type 4.
/// ponytail: value in wei as UInt64 caps a single native transfer at ~18 ETH; widen when that matters.
public struct EVMTransaction: Sendable {
    /// EIP-7702: this address may run `address`'s code. The key signed keccak256(0x05 ‖ rlp([chainId, address, nonce])).
    public struct Authorization: Sendable {
        public let chainId: UInt64
        public let address: String
        public let nonce: UInt64
        public let signature: EVMSignature
        public init(chainId: UInt64, address: String, nonce: UInt64, signature: EVMSignature) {
            (self.chainId, self.address, self.nonce, self.signature) = (chainId, address, nonce, signature)
        }
    }

    public var chainId: UInt64
    public var nonce: UInt64
    public var maxPriorityFeePerGas: UInt64
    public var maxFeePerGas: UInt64
    public var gasLimit: UInt64
    public var to: String
    public var value: UInt64
    public var data: Data
    public var authorizations: [Authorization] = []

    public init(chainId: UInt64, nonce: UInt64, maxPriorityFeePerGas: UInt64, maxFeePerGas: UInt64,
                gasLimit: UInt64, to: String, value: UInt64, data: Data) {
        self.chainId = chainId
        self.nonce = nonce
        self.maxPriorityFeePerGas = maxPriorityFeePerGas
        self.maxFeePerGas = maxFeePerGas
        self.gasLimit = gasLimit
        self.to = to
        self.value = value
        self.data = data
    }

    /// 2, or 4 when it carries authorizations.
    public var type: UInt8 { authorizations.isEmpty ? 2 : 4 }

    func fields() throws -> [RLP] {
        guard let to = Data(evmAddress: to) else { throw WalletError("Invalid recipient address: \(self.to)") }
        let base: [RLP] = [.uint(chainId), .uint(nonce), .uint(maxPriorityFeePerGas), .uint(maxFeePerGas), .uint(gasLimit),
                           .bytes(to), .uint(value), .bytes(data), .list([])]
        guard !authorizations.isEmpty else { return base }
        return base + [.list(try authorizations.map { a in
            guard let address = Data(evmAddress: a.address) else { throw WalletError("Invalid authorization address: \(a.address)") }
            return .list([.uint(a.chainId), .bytes(address), .uint(a.nonce), .uint(UInt64(a.signature.v - 27)),
                          .uint(bigEndian: a.signature.r), .uint(bigEndian: a.signature.s)])
        })]
    }

    /// type ‖ rlp(fields): the unsigned transaction, as a hardware wallet reads it.
    public func unsignedPayload() throws -> Data { Data([type]) + RLP.list(try fields()).encoded }

    /// keccak256(type ‖ rlp(fields)) — what the key signs.
    public func signingHash() throws -> Data { Keccak.hash256(try unsignedPayload()) }

    /// Raw signed transaction and its hash (the transaction id).
    public func signed(privateKey: Data) throws -> (raw: Data, hash: String) {
        try signed(with: try EVMSigner.sign(digest: try signingHash(), privateKey: privateKey))
    }

    /// The transaction with a signature made elsewhere (a Ledger), v = 27 or 28.
    public func signed(with signature: EVMSignature) throws -> (raw: Data, hash: String) {
        let raw = Data([type]) + RLP.list(try fields() + [
            .uint(UInt64(signature.v - 27)), .uint(bigEndian: signature.r), .uint(bigEndian: signature.s),
        ]).encoded
        return (raw, "0x" + Keccak.hash256(raw).hex)
    }

    /// Most this transaction can cost in fees, wei.
    public var maxFee: UInt64 { gasLimit * maxFeePerGas }

    /// The most gas × max fee per gas may come to, per network, in its smallest unit: far above a real fee, so only a
    /// broken or hostile request reaches it. Ethereum 0.05 ETH (≈ $150; a 570k-gas Morpho deposit at a 43 gwei base fee),
    /// Arbitrum, Base and Robinhood Chain 0.01 ETH (≈ $30; their calls cost cents), Polygon 10 POL (≈ $3, ten times a call
    /// at 1000 gwei; 64 bits of wei hold 18 POL at most), Tempo $10 (its fees are counted in attodollars), HyperEVM 0.02 HYPE
    /// (≈ $2; a call costs a tenth of a cent at 0.1 gwei), BNB Chain 0.01 BNB (≈ $8; a swap costs a cent at 0.05 gwei).
    public static let feeCap: [UInt64: UInt64] = [1: 50_000_000_000_000_000, 42161: 10_000_000_000_000_000, 8453: 10_000_000_000_000_000,
                                                  4663: 10_000_000_000_000_000, 137: 10_000_000_000_000_000_000, 4217: 10_000_000_000_000_000_000,
                                                  999: 20_000_000_000_000_000, 10: 10_000_000_000_000_000,
                                                  56: 10_000_000_000_000_000]

    /// Why the signer won't sign this fee, or nil: past the network's cap, or past 64 bits.
    public var feeProblem: String? {
        let (fee, overflow) = gasLimit.multipliedReportingOverflow(by: maxFeePerGas)
        guard let cap = Self.feeCap[chainId], !overflow, fee <= cap else {
            return "A network fee of \(feeText) is more than ihatecrypto signs on \(EVMRPC.names[chainId] ?? "network \(chainId)")."
        }
        return nil
    }

    /// «up to 0.000042 ETH»: the fee ceiling, for the Touch ID prompt.
    public var feeText: String {
        let (fee, overflow) = gasLimit.multipliedReportingOverflow(by: maxFeePerGas)
        return overflow ? "over 18 \(EVMRPC.coin(chainId))" : "up to \(NSDecimalNumber(decimal: Decimal(fee) / pow(10, 18)).stringValue) \(EVMRPC.coin(chainId))"
    }
}

public enum ERC20 {
    /// transfer(address,uint256)
    public static func transfer(to: String, amount: UInt64) throws -> Data {
        guard let recipient = Data(evmAddress: to) else { throw WalletError("Invalid address: \(to)") }
        return Data([0xa9, 0x05, 0x9c, 0xbb]) + Data(count: 12) + recipient + Data(count: 24) + withUnsafeBytes(of: amount.bigEndian) { Data($0) }
    }

    /// The same for amounts past 64 bits (a thousand tokens of 18 decimals), in the token's smallest units.
    public static func transfer(to: String, units: Decimal) throws -> Data {
        Data([0xa9, 0x05, 0x9c, 0xbb]) + (try ABI.address(to)) + (try ABI.word(units))
    }

    /// balanceOf(address)
    public static func balanceOf(_ owner: String) throws -> Data {
        guard let who = Data(hex: owner), who.count == 20 else { throw WalletError("Invalid address: \(owner)") }
        return Data([0x70, 0xa0, 0x82, 0x31]) + Data(count: 12) + who
    }

    /// approve(address,uint256) — always an exact amount; the guard refuses unlimited ones anyway.
    public static func approve(spender: String, amount: UInt64) throws -> Data {
        Data([0x09, 0x5e, 0xa7, 0xb3]) + (try ABI.address(spender)) + ABI.uint(amount)
    }

    /// The same for amounts past 64 bits (a thousand tokens of 18 decimals), in the token's smallest units.
    public static func approve(spender: String, units: Decimal) throws -> Data {
        Data([0x09, 0x5e, 0xa7, 0xb3]) + (try ABI.address(spender)) + (try ABI.word(units))
    }

    /// allowance(address owner, address spender)
    public static func allowance(owner: String, spender: String) throws -> Data {
        Data([0xdd, 0x62, 0xed, 0x3e]) + (try ABI.address(owner)) + (try ABI.address(spender))
    }

    /// transferWithMemo(address,uint256,bytes32): Tempo's TIP-20 transfer carrying a reference the payee asked for.
    public static func transfer(to: String, amount: UInt64, memo: Data) throws -> Data {
        guard memo.count == 32 else { throw WalletError("A memo is 32 bytes.") }
        return Data([0x95, 0x77, 0x7d, 0x59]) + (try ABI.address(to)) + ABI.uint(amount) + memo
    }
}

/// Tempo's fee rules: a plain transfer of a TIP-20 stablecoin pays its fee in that coin; any other call pays in the
/// account's chosen fee token, else pathUSD — which this wallet doesn't hold. So before its first other call (an approve,
/// Relay's deposit) the wallet picks USDC once; that call itself pays in the coin it picks.
public enum Tempo {
    /// The FeeManager precompile.
    public static let feeManager = "0xfeec000000000000000000000000000000000000"

    /// setUserToken(address)
    public static func setUserToken(_ token: String) throws -> Data { Data([0xe7, 0x89, 0x74, 0x44]) + (try ABI.address(token)) }

    /// userTokens(address): the fee token `owner` chose; the zero address when none.
    public static func userToken(_ owner: String) throws -> Data { Data([0xed, 0x49, 0x8f, 0xa8]) + (try ABI.address(owner)) }

    /// A fee in a 6-decimal stablecoin's units from gas × price in attodollars: ceil(x / 10¹²).
    public static func feeUnits(_ attodollars: UInt64) -> UInt64 { (attodollars + 999_999_999_999) / 1_000_000_000_000 }

    /// Tempo's own stablecoin exchange (a precompile): an order book between TIP-20 dollars, each pair routed through
    /// the tokens' quote tokens; a swap pays the caller (tempo.xyz/developers/docs/protocol/exchange, 2026-10-06).
    public static let exchange = "0xdec0000000000000000000000000000000000000"
    /// The dollars it trades that ihatecrypto names, 6 decimals each. USDT0 had no liquidity there (2026-10-06).
    public static let stables = ["USDC": "0x20c000000000000000000000b9537d11c60e8b50", "PATHUSD": "0x20c0000000000000000000000000000000000000",
                                 "OUSD": "0x20c0000000000000000000006a37da5c996874be", "USDT0": "0x20c00000000000000000000014f22ca97301eb73"]

    /// quoteSwapExactAmountIn(tokenIn, tokenOut, amountIn) → amountOut.
    public static func quote(_ tokenIn: String, _ tokenOut: String, units: UInt64) throws -> Data {
        Data([0xe7, 0xc9, 0x8f, 0x1a]) + (try ABI.address(tokenIn)) + (try ABI.address(tokenOut)) + ABI.uint(units)
    }

    /// swapExactAmountIn(tokenIn, tokenOut, amountIn, minAmountOut): what comes out goes to the caller.
    public static func swap(_ tokenIn: String, _ tokenOut: String, units: UInt64, minOut: UInt64) throws -> Data {
        Data([0xf8, 0x85, 0x6c, 0x0f]) + (try ABI.address(tokenIn)) + (try ABI.address(tokenOut)) + ABI.uint(units) + ABI.uint(minOut)
    }
}

/// 32-byte ABI words.
public enum ABI {
    public static func address(_ a: String) throws -> Data {
        guard let bytes = Data(evmAddress: a) else { throw WalletError("Invalid address: \(a)") }
        return Data(count: 12) + bytes
    }

    public static func uint(_ n: UInt64) -> Data { Data(count: 24) + withUnsafeBytes(of: n.bigEndian) { Data($0) } }

    /// A whole, non-negative number as a 256-bit word. Decimal keeps 38 digits: exact for any token amount a wallet
    /// holds (10²⁷ units is a billion tokens of 18 decimals).
    public static func word(_ n: Decimal) throws -> Data {
        var x = n, bytes = [UInt8]()
        guard x >= 0, x == x.whole else { throw WalletError("Not a whole token amount: \(n)") }
        while x > 0 {
            let q = (x / 256).whole
            bytes.insert(UInt8(truncating: NSDecimalNumber(decimal: x - q * 256)), at: 0)
            x = q
        }
        guard bytes.count <= 32 else { throw WalletError("Amount too large for a word: \(n)") }
        return Data(count: 32 - bytes.count) + bytes
    }

    /// ERC-20 `string` return value (symbol(), name()).
    public static func string(_ data: Data) -> String? {
        let data = Data(data)
        guard data.count >= 64, let length = uint(in: data, word: 1), length <= UInt64(data.count), data.count >= 64 + Int(length) else { return nil }
        return String(data: data.subdata(in: 64..<(64 + Int(length))), encoding: .utf8)
    }

    /// Word `i` of a return value as an address.
    public static func address(in data: Data, word i: Int) -> String? {
        let data = Data(data)   // a slice keeps its parent's indices
        return (0..<data.count / 32).contains(i) ? "0x" + data.subdata(in: (i * 32 + 12)..<((i + 1) * 32)).hex : nil
    }

    /// A `bytes[]` argument whose offset sits at byte `at` of the arguments; nil when any part runs out of the data.
    public static func bytesArray(_ args: Data, at: Int) -> [Data]? {
        let data = Data(args)   // a slice keeps its parent's indices
        func number(_ offset: Int) -> Int? {
            guard offset >= 0, offset % 32 == 0, let n = uint(in: data, word: offset / 32), n < UInt64(data.count) else { return nil }
            return Int(n)
        }
        // Offsets inside a bytes[] are 32-byte aligned; a misaligned or oversized one is someone's crafted data.
        guard let base = number(at), let count = number(base), count <= 64 else { return nil }
        var out: [Data] = []
        for i in 0..<count {
            guard let relative = number(base + 32 + i * 32), let length = number(base + 32 + relative) else { return nil }
            let start = base + 64 + relative
            guard start + length <= data.count else { return nil }
            out.append(data.subdata(in: start..<(start + length)))
        }
        return out
    }

    /// Word `i` as a number, nil when it doesn't fit 64 bits. `i` is often read from someone's data (an offset / 32): it's
    /// held to the words there before any arithmetic, since (i + 1) * 32 of a huge one would overflow and stop the app.
    public static func uint(in data: Data, word i: Int) -> UInt64? {
        let data = Data(data)   // a slice keeps its parent's indices
        guard (0..<data.count / 32).contains(i), data.subdata(in: (i * 32)..<(i * 32 + 24)).allSatisfy({ $0 == 0 }) else { return nil }
        return data.subdata(in: (i * 32 + 24)..<((i + 1) * 32)).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// decimals()'s answer as a token can have it; nil when it didn't answer (a revert, a node down, an EOA's «0x») or
    /// answered past 36 (no real token; 10^37 units overflow the amounts' Decimal). Never guessed.
    public static func decimals(_ answer: Data?) -> Int? {
        answer.flatMap { uint(in: $0, word: 0) }.flatMap { $0 <= 36 ? Int($0) : nil }
    }

    /// Word `i` as a Decimal (for 256-bit values such as Aave's ray rates).
    public static func decimal(in data: Data, word i: Int) -> Decimal? {
        let data = Data(data)   // a slice keeps its parent's indices
        guard (0..<data.count / 32).contains(i) else { return nil }
        return data.subdata(in: (i * 32)..<((i + 1) * 32)).reduce(Decimal(0)) { $0 * 256 + Decimal($1) }
    }
}

/// Ethereum JSON-RPC for one chain.
public struct EVMRPC: Sendable {
    public let url: URL
    public let chainId: UInt64
    /// Asked in turn when `url` throttles or drops a call: each retry goes to the next node instead of waiting on the
    /// same one. base.drpc.org answered «You reached Public endpoint rate limit» to every call for minutes, and each read
    /// sat through 15 s of retries before failing (a spread took 50 s and lost the Base vaults).
    public let fallbacks: [URL]
    /// Where signed transactions go instead, when set: a private relay that keeps them out of the public mempool.
    public let sendURL: URL?
    /// The app's own node for its network: the user's node set in Settings (EVMNodes) is asked before `url`. A node made
    /// for one URL (a fork, a check) never is.
    public let followsSettings: Bool

    public init(url: URL, chainId: UInt64, fallbacks: [URL] = [], sendURL: URL? = nil, followsSettings: Bool = false) {
        self.url = url
        self.chainId = chainId
        self.fallbacks = fallbacks
        self.sendURL = sendURL
        self.followsSettings = followsSettings
    }

    /// Every node a call may go to, in turn: the user's own (when this follows Settings), then `url`, then the fallbacks.
    public var nodes: [URL] { (followsSettings ? EVMNodes.custom(chainId).map { [$0] } ?? [] : []) + [url] + fallbacks }

    /// A node that can't answer this call at all — no such method, a key it turns away — while another node may: the call
    /// goes on to the next one. A revert is never that.
    static func notThisNode(_ message: String) -> Bool {
        let m = message.lowercased()
        guard !m.contains("revert") else { return false }
        return ["method not found", "not supported", "unsupported method", "method not allowed", "not whitelisted", "unauthorized",
                "invalid api key", "api key", "forbidden", "authenticat"].contains { m.contains($0) }
    }

    /// The node's «insufficient funds for gas * price + value: address 0x… have 120 want 340» (geth, Arbitrum) or «EVM
    /// error: OutOfFunds» (reth: Base, measured 2026-10-06) in words, with what to do; nil for anything else (a token's
    /// own revert included).
    static func shortOfGas(_ message: String, chainId: UInt64) -> String? {
        let m = message.lowercased()
        guard m.contains("insufficient funds") || m.contains("outoffunds"), !m.contains("revert") else { return nil }
        let coin = coin(chainId)
        // Wei, so 18 decimals; Tempo's fee is in a USD token, said without amounts.
        func amount(_ pattern: Regex<(Substring, Substring)>) -> String? {
            guard coin != "USD", let match = m.firstMatch(of: pattern), let wei = Decimal(string: String(match.1)) else { return nil }
            return "\(wei / 1_000_000_000_000_000_000) \(coin)"
        }
        let said = [amount(/have (\d+)/).map { "has \($0)" }, amount(/want (\d+)/).map { "needs \($0) with the fee" }].compactMap { $0 }
        return "Not enough \(coin) for gas: the wallet \(said.isEmpty ? "can't pay this network's fee" : said.joined(separator: " and "))."
            + " Send it a little \(coin), then try again."
    }

    /// Fallbacks (2026-10-05): each served calls, estimates with a state override, fees, nonces, receipts and
    /// eth_simulateV1, and 30 calls at once — a node without one of them would turn a retry into a failure. Not used:
    /// 1rpc (a daily cap: «You've reached the usage limit» after an hour of checks), publicnode on Arbitrum and Base
    /// (refuses receipts) and Polygon (timeouts). Solana has no free node that serves token accounts too: it keeps its one.
    public static let arbitrum = EVMRPC(url: URL(string: "https://arb1.arbitrum.io/rpc")!, chainId: 42161,
                                        fallbacks: [URL(string: "https://arbitrum.drpc.org")!], followsSettings: true)
    public static let arbitrumUSDC = "0xaf88d065e77c8cc2239327c5edb3a432268e5831"
    public static let robinhood = EVMRPC(url: URL(string: "https://rpc.mainnet.chain.robinhood.com")!, chainId: 4663,
                                         fallbacks: [URL(string: "https://robinhood.drpc.org")!], followsSettings: true)
    /// USDG (Global Dollar), Robinhood Chain's dollar, 6 decimals — docs.robinhood.com/chain/contracts.
    public static let robinhoodUSDG = "0x5fc5360d0400a0fd4f2af552add042d716f1d168"
    /// Coinbase's own node first: base.drpc.org answers 429 «Public endpoint rate limit» to every call after a short
    /// burst, so each read lost a second's retry on it. mainnet.base.org served calls, receipts, eth_simulateV1 and
    /// estimates with an override and 120 calls in bursts of 30 without an error — it queues a burst instead (30 at once:
    /// p50 5.5 s), one at a time ≈ 0.2 s (2026-11-05). Tenderly refuses eth_simulateV1 («rate limit exceeded»).
    public static let base = EVMRPC(url: URL(string: "https://mainnet.base.org")!, chainId: 8453,
                                    fallbacks: [URL(string: "https://base.gateway.tenderly.co")!, URL(string: "https://base.drpc.org")!],
                                    followsSettings: true)
    /// Circle's native USDC on Base (6 decimals).
    public static let baseUSDC = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"
    /// Polygon PoS, gas in POL; drpc serves calls, estimates and receipts (checked 2026-09-29).
    public static let polygon = EVMRPC(url: URL(string: "https://polygon.drpc.org")!, chainId: 137, fallbacks: [URL(string: "https://polygon.gateway.tenderly.co")!],
                                       followsSettings: true)
    /// Circle's native USDC on Polygon, not the bridged USDC.e.
    public static let polygonUSDC = "0x3c499c542cef5e3811e1192ce70d8cc03d5c3359"
    /// Ethereum mainnet: a supply costs dollars of gas here, so the planners weigh it before choosing it.
    /// Its transactions go through MEV Blocker (rpc.mevblocker.io): out of the public mempool, so a swap can't be
    /// front-run or sandwiched; it simulates each first and refuses one that would revert, unpaid; it takes type-4
    /// (EIP-7702) transactions — Flashbots Protect took an unfunded one without a word (checked 2026-10-05).
    public static let ethereum = EVMRPC(url: URL(string: "https://eth.drpc.org")!, chainId: 1,
                                        fallbacks: [URL(string: "https://ethereum-rpc.publicnode.com")!],
                                        sendURL: URL(string: "https://rpc.mevblocker.io")!, followsSettings: true)
    public static let ethereumUSDC = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
    /// Tempo, Stripe's payments chain: no coin of its own, fees come out of a USD stablecoin (Tempo.feeManager), and
    /// eth_getBalance answers a placeholder (4242…42) for every address, so it's never read there (checked 2026-09-30).
    public static let tempo = EVMRPC(url: URL(string: "https://rpc.mainnet.tempo.xyz")!, chainId: 4217, followsSettings: true)
    /// «Bridged USDC (Stargate)», 6 decimals: the USDC Relay delivers and MPP services charge in.
    public static let tempoUSDC = "0x20c000000000000000000000b9537d11c60e8b50"

    /// HyperEVM, Hyperliquid's EVM (chain 999), gas in HYPE at 0.1 gwei: drpc first (the official node allows 100 calls a
    /// minute an address), then Hyperliquid's own and Hypurrscan's; each served fees and estimates (checked 2026-10-06).
    public static let hyperevm = EVMRPC(url: URL(string: "https://hyperliquid.drpc.org")!, chainId: 999,
                                        fallbacks: [URL(string: "https://rpc.hyperliquid.xyz/evm")!, URL(string: "https://rpc.hypurrscan.io")!],
                                        followsSettings: true)
    /// Circle's native USDC on HyperEVM, 6 decimals: the one Relay delivers (its /chains, 2026-10-06).
    public static let hyperevmUSDC = "0xb88339cb7199b77e23db6e890353e22632ba630f"

    /// Optimism (OP Mainnet), gas in ETH at ≈ 0.001 gwei plus its L1 data fee: Optimism's own node, then drpc, which
    /// answered 429 to every call on 2026-11-05 (the official one served calls, receipts, eth_simulateV1, estimates with
    /// an override and 120 calls in bursts of 30). publicnode refuses receipts («Archive requests require a personal token»).
    public static let optimism = EVMRPC(url: URL(string: "https://mainnet.optimism.io")!, chainId: 10,
                                        fallbacks: [URL(string: "https://optimism.drpc.org")!], followsSettings: true)
    /// Circle's native USDC on Optimism, the one Relay delivers.
    public static let optimismUSDC = "0x0b2c639c533813f4aa9d7837caf62653d097ff85"

    /// BNB Chain (BSC), gas in BNB at 0.05 gwei: BNB Chain's own seed node, then publicnode, then drpc, which answered 429
    /// to every call on 2026-11-05 (the other two served calls, receipts, eth_simulateV1, estimates with an override and
    /// 120 calls in bursts of 30).
    public static let bnb = EVMRPC(url: URL(string: "https://bsc-dataseed.bnbchain.org")!, chainId: 56,
                                   fallbacks: [URL(string: "https://bsc-rpc.publicnode.com")!, URL(string: "https://bsc.drpc.org")!],
                                   followsSettings: true)
    /// Binance-Peg USDC on BNB Chain, the one Relay delivers — 18 decimals, not 6 (its decimals(), 2026-10-08).
    public static let bnbUSDC = "0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d"

    /// The only networks the signer signs for: the app's signing process and the CLI check the same list.
    public static let signable: Set<UInt64> = [1, 137, 42161, 8453, 4663, 4217, 999, 10, 56]

    /// The networks by name, for what the signer says it signs.
    public static let names: [UInt64: String] = [1: "Ethereum", 137: "Polygon", 42161: "Arbitrum", 8453: "Base", 4663: "Robinhood Chain", 4217: "Tempo",
                                                 999: "HyperEVM", 10: "Optimism", 56: "BNB Chain"]
    /// What a network's fees and `value` are counted in: Polygon's POL, HyperEVM's HYPE, BNB Chain's BNB, Tempo's dollars
    /// (it has no coin), else ETH.
    public static func coin(_ chainId: UInt64) -> String {
        chainId == 137 ? "POL" : chainId == 999 ? "HYPE" : chainId == 56 ? "BNB" : chainId == 4217 ? "USD" : "ETH"
    }
    /// The dollars ihatecrypto moves, by contract: their symbol for the Touch ID prompt.
    public static let dollars: [String: String] = [baseUSDC: "USDC", arbitrumUSDC: "USDC", polygonUSDC: "USDC", ethereumUSDC: "USDC",
                                                   tempoUSDC: "USDC", robinhoodUSDG: "USDG", hyperevmUSDC: "USDC", optimismUSDC: "USDC", bnbUSDC: "USDC"]
    /// Their decimals: 6, but BNB Chain's Binance-Peg USDC has 18 — the prompt would say a trillion times the amount.
    public static func dollarDecimals(_ token: String) -> Int16 { token.lowercased() == bnbUSDC ? 18 : 6 }

    /// eth_call: the raw return value.
    public func read(_ to: String, _ data: Data) async throws -> Data {
        let hex = try await call("eth_call", [["to": to, "data": "0x" + data.hex], "latest"]) as? String ?? "0x"
        return Data(hex: String(hex.dropFirst(2))) ?? Data()
    }

    public func call(_ method: String, _ params: [Any]) async throws -> Any {
        let nodes = self.nodes
        var attempt = 0
        var request = URLRequest(url: nodes[0], timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        // Public nodes throttle bursts, drop connections and have bad seconds: wait and ask again, up to about half a
        // minute (reads and sends alike are safe to repeat — a resent raw transaction is the same transaction). What
        // the node answered on purpose (a revert, a short balance) is final at once.
        return try await RPCRetry.run {
            request.url = nodes[attempt % nodes.count]
            attempt += 1
            return try await URLSession.shared.data(for: request)
        } answer: { data, status in
            // A key turned away (401, 403) or a call a node doesn't serve goes on to the next node, when there is one.
            let elsewhere = nodes.count > 1
            guard let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw RPCRetry.Again(status >= 500 || status == 429 || (elsewhere && (status == 401 || status == 403)),
                                     WalletError("EVM RPC \(method): HTTP \(status), response isn't JSON: \(String(decoding: data.prefix(120), as: UTF8.self))"))
            }
            if let error = reply["error"] as? [String: Any] {
                let message = error["message"] as? String ?? "\(error)"
                if let short = Self.shortOfGas(message, chainId: chainId) { throw WalletError(short) }
                throw RPCRetry.Again(status == 429 || RPCRetry.transient(message) || (elsewhere && (status == 401 || status == 403 || Self.notThisNode(message))),
                                     WalletError("EVM RPC \(method): \(message)"))
            }
            return reply["result"] ?? NSNull()
        }
    }

    public func quantity(_ method: String, _ params: [Any]) async throws -> UInt64 {
        let answer = try await call(method, params)
        guard let hex = answer as? String, let n = UInt64(hex.dropFirst(2), radix: 16) else {
            throw WalletError("EVM RPC \(method): not a number (\(String(String(describing: answer).prefix(60))))")
        }
        return n
    }

    /// The coin at `address`, in wei. 2⁶⁴ wei is 18.45 coins: 20 ETH (0x1158e460913d00000) was «not a number» as UInt64.
    public func balance(_ address: String) async throws -> UInt128 {
        let answer = try await call("eth_getBalance", [address, "latest"])
        guard let wei = Self.wei(answer) else { throw WalletError("EVM RPC eth_getBalance: not a number (\(String(String(describing: answer).prefix(60))))") }
        return wei
    }
    /// A JSON-RPC quantity up to 128 bits; nil for anything else.
    static func wei(_ answer: Any) -> UInt128? { (answer as? String).flatMap { $0.hasPrefix("0x") ? UInt128($0.dropFirst(2), radix: 16) : nil } }
    public func nonce(_ address: String) async throws -> UInt64 { try await quantity("eth_getTransactionCount", [address, "pending"]) }

    public func tokenBalance(_ token: String, owner: String) async throws -> UInt64 {
        let hex = try await call("eth_call", [["to": token, "data": "0x" + (try ERC20.balanceOf(owner)).hex], "latest"]) as? String ?? "0x0"
        return UInt64(String(hex.dropFirst(2).drop(while: { $0 == "0" })), radix: 16) ?? 0
    }

    /// Current fees with headroom: max fee = 2 × base fee + tip.
    public func fees() async throws -> (maxPriority: UInt64, maxFee: UInt64) {
        let base = try await quantity("eth_gasPrice", [])
        let tip = (try? await quantity("eth_maxPriorityFeePerGas", [])) ?? 0
        return (tip, base * 2 + tip)
    }

    /// eth_estimateGas as a dry run: fails if the call would revert or the balance is short.
    /// `runningCodeOf`: the dry run as if `from` were already delegated to that contract (EIP-7702), by a state override
    /// of its code — every node ihatecrypto uses takes one; drpc drops a transaction's authorizationList from an estimate.
    public func estimateGas(from: String, to: String, value: UInt64, data: Data, runningCodeOf delegate: String? = nil) async throws -> UInt64 {
        let tx: [String: String] = ["from": from, "to": to, "value": "0x" + String(value, radix: 16), "data": "0x" + data.hex]
        guard let delegate else { return try await quantity("eth_estimateGas", [tx]) }
        return try await quantity("eth_estimateGas", [tx, "latest", [from: ["code": "0xef0100" + delegate.dropFirst(2).lowercased()]]])
    }

    public func send(_ raw: Data) async throws -> String {
        let node = sendURL.map { EVMRPC(url: $0, chainId: chainId) } ?? self
        do {
            guard let hash = try await node.call("eth_sendRawTransaction", ["0x" + raw.hex]) as? String else { throw WalletError("No transaction hash") }
            return hash
        } catch let error as WalletError where error.message.lowercased().contains("already known") || error.message.lowercased().contains("known transaction") {
            // A retry after the first send got through: it's the same transaction, waiting for its block.
            return "0x" + Keccak.hash256(raw).hex
        }
    }

    /// Runs the transaction on the latest block without sending it (eth_simulateV1): what `from` gains and loses.
    public func simulate(from: String, to: String, value: UInt64, data: Data) async throws -> EVMSimulation {
        try await simulate(from: from, calls: [(to, value, data)])
    }

    /// Several calls one after another in one block (an approve, then the call that spends it): the changes of all of
    /// them together, or the first one's revert.
    public func simulate(from: String, calls: [(to: String, value: UInt64, data: Data)]) async throws -> EVMSimulation {
        let txs: [[String: Any]] = calls.map { ["from": from, "to": $0.to, "value": "0x" + String($0.value, radix: 16), "data": "0x" + $0.data.hex] }
        return try EVMSimulation(try await call("eth_simulateV1", [["blockStateCalls": [["calls": txs]], "traceTransfers": true], "latest"]), owner: from)
    }

    /// Waits for a receipt; true if the transaction succeeded.
    public func waitForReceipt(_ hash: String, timeout: TimeInterval = 120) async throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let receipt = try await call("eth_getTransactionReceipt", [hash]) as? [String: Any], let status = receipt["status"] as? String {
                return status == "0x1"
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw WalletError("No receipt after \(Int(timeout)) s: \(hash)")
    }
}

extension Decimal {
    /// Wei as a Decimal: exact for any UInt128 (its mantissa is 128 bits; Decimal(exactly: UInt128.max) checked).
    public init(_ value: UInt128) { self = Decimal(exactly: value)! }

    /// Rounded down to a whole number.
    public var whole: Decimal {
        var x = self, out = Decimal()
        NSDecimalRound(&out, &x, 0, .down)
        return out
    }
}

/// One eth_simulateV1 result, read as one address's balance changes. With traceTransfers the node reports native
/// coin moves as Transfer logs of 0xeeee…eeee, which no contract can emit. Token moves are their contracts' own Transfer
/// logs (plus WETH9's Deposit/Withdrawal, which emit none) — a contract can log anything, so a token is shown by its address.
public struct EVMSimulation: Equatable, Sendable {
    public static let native = "0xeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
    /// EIP-7708 (Glamsterdam): the chain itself logs every coin move as a Transfer from SYSTEM_ADDRESS, and geth turns
    /// traceTransfers off once it's live. Read as `native`; a node that sends both is counted once, by 0xeeee.
    static let system = "0xfffffffffffffffffffffffffffffffffffffffe"
    /// WETH9 on Ethereum and Base; Arbitrum's WETH logs a Transfer on wrap.
    /// WETH on Ethereum and the OP chains, WHYPE on HyperEVM, WBNB on BNB Chain (the same WETH9 code).
    static let weth9: Set<String> = ["0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2", "0x4200000000000000000000000000000000000006",
                                     "0x5555555555555555555555555555555555555555", "0xbb4cdb9cbd36b01bd1cbaebf2de08d9173bc095c"]
    static let transfer = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"
    static let deposit = "0xe1fffcc4923d04b559f4d29a8bfc6cda04eb5b0d3c460751c2402c5c5cc9109c"
    static let withdrawal = "0x7fcf532c15f0a6db0bd6d0e038bea71d30d808c7d98cb3bf7268a95bf5081b65"

    /// Why the call reverts; nil when it succeeds.
    public var revert: String?
    /// Net change per asset contract (`native` for the coin), in raw units; an NFT collection counts items. No zeros.
    public var changes: [String: Decimal] = [:]
    /// ERC-721 collections among `changes`.
    public var nfts: Set<String> = []
    /// Rights this wallet hands out in the simulated calls, read from the events standard contracts emit: an approve, all
    /// NFTs, Permit2, an operator, Morpho's authorization, Aave's credit delegation, a contract's ownership. A balance
    /// that doesn't move can still be given away: this is what the card's balances can't show.
    public var grants: [Grant] = []

    public struct Grant: Equatable, Sendable {
        /// approve, nft, all, permit2, operator, authorization, credit, ownership
        public let kind: String
        /// The contract that logged it (the token, Permit2, Morpho…).
        public let asset: String
        /// Who gets the right.
        public let to: String
        public let unlimited: Bool
        public init(kind: String, asset: String, to: String, unlimited: Bool) { (self.kind, self.asset, self.to, self.unlimited) = (kind, asset, to, unlimited) }
    }

    /// (event, kind, topic of the owner, topic of whoever gets the right; nil = word 0 of the data says how much or whether)
    static let grantEvents: [(topic: String, kind: String, owner: Int, to: Int)] = [
        ("Approval(address,address,uint256)", "approve", 1, 2), ("ApprovalForAll(address,address,bool)", "all", 1, 2),
        ("Approval(address,address,address,uint160,uint48)", "permit2", 1, 3), ("OperatorSet(address,address,bool)", "operator", 1, 2),
        ("SetAuthorization(address,address,address,bool)", "authorization", 2, 3),
        ("BorrowAllowanceDelegated(address,address,address,uint256)", "credit", 1, 2), ("OwnershipTransferred(address,address)", "ownership", 1, 2),
    ].map { ("0x" + Keccak.hash256(Data($0.0.utf8)).hex, $0.1, $0.2, $0.3) }

    public init(_ result: Any, owner: String) throws {
        guard let calls = (result as? [[String: Any]])?.first?["calls"] as? [[String: Any]], !calls.isEmpty else {
            throw WalletError("eth_simulateV1: unexpected reply")
        }
        if let failed = calls.firstIndex(where: { $0["status"] as? String != "0x1" }) {
            let why = (calls[failed]["error"] as? [String: Any])?["message"] as? String ?? "reverted"
            revert = calls.count > 1 ? "call \(failed + 1) of \(calls.count): \(why)" : why
            return
        }
        let me = owner.lowercased().dropFirst(2)
        let logs = calls.flatMap { $0["logs"] as? [[String: Any]] ?? [] }
        let traced = logs.contains { ($0["address"] as? String)?.lowercased() == Self.native }
        for log in logs {
            guard var asset = (log["address"] as? String)?.lowercased(), let topics = log["topics"] as? [String], let event = topics.first else { continue }
            if asset == Self.system {
                if traced { continue }
                asset = Self.native
            }
            if let g = Self.grant(asset: asset, topics: topics.map { $0.lowercased() }, data: Data(hex: log["data"] as? String ?? "0x") ?? Data(), me: String(me)) {
                grants.append(g)
            }
            let amount = Data(hex: log["data"] as? String ?? "0x").flatMap { ABI.decimal(in: $0, word: 0) } ?? 0
            var from = "", to = "", n = amount
            switch (event, topics.count) {
            case (Self.transfer, 3): (from, to) = (topics[1], topics[2])
            case (Self.transfer, 4): (from, to, n) = (topics[1], topics[2], 1); nfts.insert(asset)
            case (Self.deposit, 2) where Self.weth9.contains(asset): to = topics[1]
            case (Self.withdrawal, 2) where Self.weth9.contains(asset): from = topics[1]
            default: continue
            }
            if from.lowercased().hasSuffix(me) { changes[asset, default: 0] -= n }
            if to.lowercased().hasSuffix(me) { changes[asset, default: 0] += n }
        }
        changes = changes.filter { $0.value != 0 }
    }

    /// A right `me` gives in this log, or nil (another owner, or a revoke: zero, false).
    static func grant(asset: String, topics: [String], data: Data, me: String) -> Grant? {
        guard let e = grantEvents.first(where: { $0.topic == topics.first }), topics.count > max(e.owner, e.to), topics[e.owner].hasSuffix(me) else { return nil }
        let to = "0x" + topics[e.to].suffix(40)
        // Nobody: the zero address clears an approval (older ERC-721s log Approval(owner, 0, id) on every transfer).
        guard to != "0x" + String(repeating: "0", count: 40) else { return nil }
        // An ERC-721 approve carries its token id as a fourth topic: one NFT, no amount in the data.
        if e.kind == "approve", topics.count == 4 { return Grant(kind: "nft", asset: asset, to: to, unlimited: false) }
        if e.kind == "ownership" { return Grant(kind: e.kind, asset: asset, to: to, unlimited: true) }
        let word = data.count >= 32 ? Data(data.prefix(32)) : Data(count: 32)
        guard word.contains(where: { $0 != 0 }) else { return nil }
        // A bool says only yes; an amount past 2^128 is as good as unlimited (max uint256, max uint160).
        let flag = ["all", "operator", "authorization"].contains(e.kind)
        return Grant(kind: e.kind, asset: asset, to: to, unlimited: flag || word.prefix(16).contains { $0 != 0 })
    }
}

/// What a Uniswap v2 or v3 swap trades, read from its calldata where the router reads it. `sells` and `amountIn` nil:
/// the network's coin sent with the call. `exactIn`: `amountOut` is the least that comes back, else `amountIn` is the
/// most that is taken.
public struct SwapTerms: Equatable, Sendable {
    public let sells: String?, buys: String
    public let amountIn: Data?, amountOut: Data
    public let exactIn: Bool

    /// nil: not one of these swaps, or a path that runs out of the data (the swap is still asked about, with no amounts).
    static func read(_ selector: String, _ args: Data) -> SwapTerms? {
        func word(_ i: Int) -> Data? { (0..<args.count / 32).contains(i) ? args.subdata(in: (i * 32)..<((i + 1) * 32)) : nil }
        func address(_ i: Int) -> String? { word(i).map { "0x" + $0.suffix(20).hex } }
        func offset(_ i: Int) -> Int? { ABI.uint(in: args, word: i).flatMap { $0 % 32 == 0 && $0 < UInt64(args.count) ? Int($0 / 32) : nil } }
        // v2's path: address[] behind the offset in word `i`, the token sold first.
        func v2(_ i: Int) -> (String, String)? {
            guard let at = offset(i), let n = ABI.uint(in: args, word: at), (2...8).contains(n),
                  let first = address(at + 1), let last = address(at + Int(n)) else { return nil }
            return (first, last)
        }
        // v3's path: bytes behind the tuple's own offset (the tuple starts at word 1): token, then (fee, token) per hop.
        // Hops are counted as the router counts them (one pool, and one more while 66 bytes or more are left), so bytes
        // after the last whole hop, which the router never reads, don't move the last token.
        func v3() -> (String, String)? {
            guard let at = offset(1), let n = ABI.uint(in: args, word: 1 + at), n >= 43, n <= 20 + 23 * 8 + 22,
                  args.count >= (2 + at) * 32 + Int(n) else { return nil }
            let path = args.subdata(in: ((2 + at) * 32)..<((2 + at) * 32 + Int(n))), hops = (Int(n) - 43) / 23 + 1
            return ("0x" + path.prefix(20).hex, "0x" + path.subdata(in: (23 * hops)..<(23 * hops + 20)).hex)
        }
        func terms(_ pair: (String, String)?, in i: Int?, out o: Int, exactIn: Bool) -> SwapTerms? {
            guard let pair, let out = word(o) else { return nil }
            guard let i else { return SwapTerms(sells: nil, buys: pair.1, amountIn: nil, amountOut: out, exactIn: exactIn) }
            guard let amountIn = word(i) else { return nil }
            return SwapTerms(sells: pair.0, buys: pair.1, amountIn: amountIn, amountOut: out, exactIn: exactIn)
        }
        func single() -> (String, String)? { address(0).flatMap { a in address(1).map { (a, $0) } } }
        // An exact-output path is written backwards: the token bought first.
        func backwards(_ p: (String, String)?) -> (String, String)? { p.map { ($0.1, $0.0) } }
        return switch selector {
        // exactInputSingle and exactOutputSingle: SwapRouter02's, then the first SwapRouter's (a deadline before the amounts).
        case "04e45aaf": terms(single(), in: 4, out: 5, exactIn: true)
        case "5023b4df": terms(single(), in: 5, out: 4, exactIn: false)
        case "414bf389": terms(single(), in: 5, out: 6, exactIn: true)
        case "db3e2198": terms(single(), in: 6, out: 5, exactIn: false)
        // exactInput and exactOutput((path, recipient, [deadline,] amount, limit)).
        case "b858183f": terms(v3(), in: 3, out: 4, exactIn: true)
        case "09b81346": terms(backwards(v3()), in: 4, out: 3, exactIn: false)
        case "c04b8d59": terms(v3(), in: 4, out: 5, exactIn: true)
        case "f28c0498": terms(backwards(v3()), in: 5, out: 4, exactIn: false)
        // v2: (amountIn, amountOutMin, path, to…) and (amountOut, amountInMax, path, to…).
        case "38ed1739", "5c11d795", "18cbafe5", "791ac947", "472b43f3": terms(v2(2), in: 0, out: 1, exactIn: true)
        case "8803dbee", "4a25d94a", "42712a67": terms(v2(2), in: 1, out: 0, exactIn: false)
        // The coin in, as the call's value: (amountOutMin, path, to, deadline) and (amountOut, path, to, deadline).
        case "7ff36ab5", "b6f9de95": terms(v2(1), in: nil, out: 0, exactIn: true)
        case "fb3bdb41": terms(v2(1), in: nil, out: 0, exactIn: false)
        default: nil
        }
    }
}

/// What an EVM transaction's calldata asks for, as far as token safety goes. The drainers' tools — unlimited
/// approvals, operator rights over all NFTs, permit calls, pulling tokens out of the sender — are refused.
public enum EVMCall: Equatable, Sendable {
    /// Empty data: a plain transfer of the native coin.
    case plain
    case approve(spender: String, amount: Data)
    case increaseAllowance(spender: String, amount: Data)
    case transfer(to: String, amount: Data)
    case transferFrom(from: String, to: String, amount: Data)
    case setApprovalForAll(operator: String, approved: Bool)
    case permit
    /// Any other contract function, by selector.
    /// A Uniswap swap (v3's SwapRouter02 exactInput/exactInputSingle, v2's Router02): who gets what comes out, and what
    /// it trades when the signer can read that (nil: a multicall of several swaps).
    case swap(recipient: String, terms: SwapTerms? = nil)
    /// An ERC-4626 vault (Morpho): who gets the shares or the assets, and whose shares are spent (nil for a deposit).
    case vault(receiver: String, owner: String?)
    /// A lending pool (Aave's supply, deposit or withdraw): who gets the aTokens or the withdrawn asset.
    case lending(beneficiary: String)
    /// Merkl's Distributor.claim: whom each reward is paid to.
    case claim(recipients: [String])
    /// Permit2.approve: lets `spender` pull up to `amount` of `token` until `expiration` (unix seconds).
    case permit2Approve(token: String, spender: String, amount: Data, expiration: UInt64)
    /// The Universal Router's v4 swap in exactly this app's shape (UniswapV4.decodeExecute): it pays the caller.
    case v4Swap(UniswapV4.Swap)
    /// KyberSwap's router swap (KyberSwap.decode): who gets what comes out, and who else takes a fee.
    case kyberSwap(KyberSwap.Swap)
    /// ERC-721 or ERC-1155 safeTransferFrom / safeBatchTransferFrom: NFTs (or game items) from `from` to `to`.
    case nftTransfer(from: String, to: String)
    /// Aave's approveDelegation, Morpho Blue's setAuthorization, Compound III's allow, ERC-6909's setOperator: `to` may
    /// borrow against or manage this wallet's positions, or move its tokens in that contract.
    case delegation(to: String, granted: Bool)
    /// WETH9.deposit(): the coins sent with it come back to the sender as the wrapped token.
    case wrap
    /// WETH9.withdraw(amount): that much of the wrapped token back to the sender as the coin.
    case unwrap(amount: Data)
    /// Circle's CCTP burn: `amount` of USDC minted on `domain` to `recipient` (nil: not an EVM address).
    case cctpBurn(recipient: String?, domain: UInt32, amount: Data)
    /// A LayerZero OFT's send (Tether's USDT0): `amount` of the token leaves for `recipient` on the network `eid` (nil: not
    /// an EVM address, or unreadable); `plain`: no options, compose message or command with it; `refund` gets back what
    /// LayerZero doesn't take of the fee sent as the call's value.
    case oftSend(recipient: String?, eid: UInt32, amount: Data, plain: Bool, refund: String)
    /// Aave's borrow: `amount` of `asset` sent to the caller, the debt on `onBehalfOf`; its repay pays down that debt.
    case borrow(asset: String, amount: Data, onBehalfOf: String)
    case repay(asset: String, amount: Data, onBehalfOf: String)
    /// Safe's execTransaction: the multisig at the call's `to` makes this move (to, value wei as a word, data), signed by its owners.
    case multisigExec(to: String, value: Data, data: Data, operation: UInt8)
    case contract(selector: String)

    public static func decode(_ data: Data) -> EVMCall {
        // Calldata shorter than a selector still runs a contract's fallback: only none at all is a plain send.
        guard data.count >= 4 else { return data.isEmpty ? .plain : .contract(selector: "0x" + data.hex) }
        if let e = Safe.readExec(data) { return .multisigExec(to: e.to, value: e.value, data: e.data, operation: e.operation) }
        let selector = data.prefix(4).hex
        let args = data.dropFirst(4)
        func word(_ i: Int) -> Data? { args.count >= (i + 1) * 32 ? Data(args.dropFirst(i * 32).prefix(32)) : nil }
        func address(_ i: Int) -> String? { word(i).map { "0x" + $0.suffix(20).hex } }
        // A swap paying word i's address. `literal`: a router that reads 0x…01 as address 1, not as the caller (only
        // SwapRouter02 does): the output would be lost, so it isn't read as a swap paying this wallet.
        func payee(_ i: Int, literal: Bool = false) -> EVMCall? {
            guard let r = address(i), !literal || r.lowercased() != Self.msgSender else { return nil }
            return .swap(recipient: r, terms: SwapTerms.read(selector, Data(args)))
        }
        // A call that takes a right back (a zero amount, a «false») is read as one only exactly as long as it is: with
        // anything after it, it's the contract's own call and asked about. At any contract and with any tail it was
        // «a revoke», and no one was asked (the 2026-11-15 review). One that gives a right is read whatever follows it,
        // so it's still refused, or its spender asked about.
        func whole(_ word: Data) -> Bool { word.contains { $0 != 0 } || args.count == 64 }
        switch selector {
        // approve is read with any tail, a zero one too: ERC-721 shares the selector, and token 0 handed to its spender
        // must stay a payee's. A zero with a tail is refused instead (targetRefusal).
        case "095ea7b3": if let s = address(0), let a = word(1) { return .approve(spender: s, amount: a) }
        // increaseAllowance, and increaseApproval of older tokens (WBTC, LINK, OpenZeppelin before 2.0).
        case "39509351", "d73dd623": if let s = address(0), let a = word(1), whole(a) { return .increaseAllowance(spender: s, amount: a) }
        // Tempo's transferWithMemo pays like transfer: the same recipient check applies.
        case "a9059cbb", "95777d59": if let t = address(0), let a = word(1) { return .transfer(to: t, amount: a) }
        case "23b872dd": if let f = address(0), let t = address(1), let a = word(2) { return .transferFrom(from: f, to: t, amount: a) }
        // Any non-zero word grants: a contract that doesn't check the bool is 0 or 1 (ABI coder v1, Solady) reads 2 as yes.
        case "a22cb465": if let o = address(0), let b = word(1), whole(b) { return .setApprovalForAll(operator: o, approved: b.contains { $0 != 0 }) }
        case "d505accf", "8fcbaf0c": return .permit
        // Uniswap v3's exactInputSingle and exactOutputSingle, SwapRouter02's and the first SwapRouter's (with a deadline):
        // a tuple of plain fields, the recipient fourth.
        case "04e45aaf", "5023b4df": if let swap = payee(3) { return swap }
        case "414bf389", "db3e2198": if let swap = payee(3, literal: true) { return swap }
        // exactInput and exactOutput((bytes path, address recipient, …)), both routers: the tuple sits behind an offset,
        // read only where the app's own encoder puts it (0x20). A site could point it elsewhere: the router would pay the
        // recipient there while word 2 named this wallet.
        case "b858183f", "09b81346": if ABI.uint(in: Data(args), word: 0) == 32, let swap = payee(2) { return swap }
        case "c04b8d59", "f28c0498": if ABI.uint(in: Data(args), word: 0) == 32, let swap = payee(2, literal: true) { return swap }
        // Uniswap v2's Router02: swapExactTokensForTokens, …ForETH, swapTokensForExactTokens, …ForExactETH and the
        // fee-on-transfer forms, all (amount, amount, path, to, deadline); SwapRouter02's v2 swaps, (amount, amount, path,
        // to): `to` gets what comes out.
        case "38ed1739", "5c11d795", "18cbafe5", "791ac947", "8803dbee", "4a25d94a": if let swap = payee(3, literal: true) { return swap }
        case "472b43f3", "42712a67": if let swap = payee(3) { return swap }
        // The ETH-in forms, (amount, path, to, deadline): swapExactETHForTokens, swapETHForExactTokens, the fee-on-transfer one.
        case "7ff36ab5", "fb3bdb41", "b6f9de95": if let swap = payee(2, literal: true) { return swap }
        // SwapRouter02's multicall(bytes[]), with a deadline or a previous block hash: read only when every call in it is
        // a swap or a payout this decoder knows; then it is the swap paying whoever its calls pay.
        case "ac9650d8", "5ae401dc", "1f0464d1":
            if let swap = Self.multicallSwap(Data(args), arrayWord: selector == "ac9650d8" ? 0 : 1) { return .swap(recipient: swap.recipient, terms: swap.terms) }
        case "6e553f65": if let r = address(1) { return .vault(receiver: r, owner: nil) }
        case "b460af94", "ba087652": if let r = address(1), let o = address(2) { return .vault(receiver: r, owner: o) }
        // Aave: supply/deposit(asset, amount, onBehalfOf, referral) and withdraw(asset, amount, to): the third word.
        case "617ba037", "e8eda9df", "69328dec": if let b = address(2) { return .lending(beneficiary: b) }
        case "71ee95c0": if let r = Merkl.recipients(data) { return .claim(recipients: r) }
        case "87517c45": if let t = address(0), let s = address(1), let a = word(2), let e = ABI.uint(in: Data(args), word: 3) { return .permit2Approve(token: t, spender: s, amount: a, expiration: e) }
        // Any other Universal Router call stays a plain contract call (a site's own swap), read as before.
        case "3593564c": if let swap = UniswapV4.decodeExecute(data) { return .v4Swap(swap) }
        case "e21fd0e9": if let swap = KyberSwap.decode(data) { return .kyberSwap(swap) }
        case "42842e0e", "b88d4fde", "f242432a", "2eb2c2d6": if let f = address(0), let t = address(1) { return .nftTransfer(from: f, to: t) }
        case "c04a8a10": if let d = address(0), let a = word(1), whole(a) { return .delegation(to: d, granted: a.contains { $0 != 0 }) }
        // Morpho Blue's setAuthorization, Compound III's allow and ERC-6909's setOperator: (address, bool).
        case "eecea000", "110496e5", "558a7297": if let d = address(0), let b = word(1), whole(b) { return .delegation(to: d, granted: b.contains { $0 != 0 }) }
        // WETH9's deposit() and withdraw(amount), exactly as long as they are: with anything after them the call isn't
        // read as one (the 2026-11-13 review: a tail went unseen under «unwrap»).
        case "d0e30db0": if args.isEmpty { return .wrap }
        case "2e1a7d4d": if args.count == 32, let a = word(0) { return .unwrap(amount: a) }
        // Tempo's exchange: swapExactAmountIn(tokenIn, tokenOut, amountIn, minAmountOut), its four words and nothing more,
        // pays the caller. A swap like any other: its amounts go on the prompt and it asks afresh (it was an unread call
        // that read «swap dollars» whatever its calldata, inside any session its approval opened: the 2026-11-13 review).
        case "f8856c0f":
            // Its amounts are uint128: a word past that isn't read as one (a prompt's «at least» could say more than the
            // exchange holds the swap to).
            if args.count == 128, let sells = address(0), let buys = address(1), let amountIn = word(2), let least = word(3),
               (amountIn.prefix(16) + least.prefix(16)).allSatisfy({ $0 == 0 }) {
                return .swap(recipient: Self.msgSender, terms: SwapTerms(sells: sells, buys: buys, amountIn: amountIn, amountOut: least, exactIn: true))
            }
        case "8e0250ee", "779b432d": if let b = CCTP.readBurn(data) { return .cctpBurn(recipient: b.recipient, domain: b.domain, amount: b.amount) }
        // A send that can't be read is still a send: it's refused, not signed as some contract's call.
        case "c7c7f5b3":
            let s = USDT0.readSend(data)
            return .oftSend(recipient: s?.recipient, eid: s?.eid ?? 0, amount: s?.amount ?? Data(count: 32), plain: s?.plain ?? false, refund: s?.refund ?? "")
        case "a415bcad": if let a = address(0), let x = word(1), let o = address(4) { return .borrow(asset: a, amount: x, onBehalfOf: o) }
        case "573ade81": if let a = address(0), let x = word(1), let o = address(3) { return .repay(asset: a, amount: x, onBehalfOf: o) }
        default: break
        }
        return .contract(selector: "0x" + selector)
    }

    /// SwapRouter02's stand-ins for a recipient: MSG_SENDER is the caller, ADDRESS_THIS the router itself, which holds
    /// the output for a later call of the same multicall to pay out.
    public static let msgSender = "0x0000000000000000000000000000000000000001", addressThis = "0x0000000000000000000000000000000000000002"

    /// Whom a SwapRouter02 multicall pays: the first payee that isn't the caller (so the swap check refuses it), else the
    /// caller. nil when a call in it is one this decoder doesn't know, or when anything is left in the router (a swap to
    /// ADDRESS_THIS, wrapETH, pull): whether a later payout takes that same token isn't read here, and a decoy payout
    /// (refundETH, an unwrap of nothing) would leave it for anyone to sweep. It stays a plain contract call then.
    /// `terms`: the amounts of its one swap; of several, none. A multicall inside a multicall isn't read: the router's
    /// own calls never nest, and reading one inside another, level after level, ran a page's transaction out of stack.
    static func multicallSwap(_ args: Data, arrayWord: Int) -> (recipient: String, terms: SwapTerms?)? {
        guard let calls = ABI.bytesArray(args, at: arrayWord * 32), !calls.isEmpty else { return nil }
        var payees: [String] = [], swaps: [SwapTerms?] = []
        for call in calls {
            guard call.count >= 4 else { return nil }
            let inner = call.dropFirst(4)
            func address(_ i: Int) -> String? { inner.count >= (i + 1) * 32 ? "0x" + Data(inner.dropFirst(i * 32).prefix(32)).suffix(20).hex : nil }
            switch call.prefix(4).hex {
            // unwrapWETH9(min, recipient), sweepToken(token, min, recipient): pay out what the router holds.
            case "49404b7c": guard let r = address(1) else { return nil }; payees.append(r)
            case "df2ab5bb": guard let r = address(2) else { return nil }; payees.append(r)
            // unwrapWETH9(min), sweepToken(token, min), refundETH(): to the caller.
            case "49616997", "e90a182f", "12210e8a": payees.append(msgSender)
            // wrapETH(value), pull(token, value): into the router, from the caller. Another multicall: not read.
            case "1c58db4f", "f2d5d56b", "ac9650d8", "5ae401dc", "1f0464d1": return nil
            default:
                guard case .swap(let r, let t) = decode(Data(call)), r.lowercased() != addressThis else { return nil }
                payees.append(r)
                swaps.append(t)
            }
        }
        // Read whole (the 2026-10-24 review): a multicall paying this wallet in one swap and someone else in the next names
        // two payees besides the caller, and comes back as «several payees» — never this wallet — so the swap check refuses it.
        let named = Set(payees.map { $0.lowercased() }).subtracting([msgSender])
        let terms = swaps.count == 1 ? swaps[0] : nil
        if named.count > 1 { return ("several payees", terms) }
        return (named.first ?? msgSender, terms)
    }

    /// What the transaction does, in words for the Touch ID prompt, which reads «ihatecrypto is trying to <this>»:
    /// «send 0.185357 USDC to 0x060b…9Ff0 on Tempo». Read from the calldata by the signer itself, never from the app's
    /// description of it; a token or contract it doesn't know is named by its address.
    /// `site` and `multisig` as in `unreadTarget`: a call read by its selector at a contract that isn't its protocol's own
    /// is that contract's call and is named as one. «swap … on Uniswap» was the prompt for a call to Relay's proxy, and
    /// «the multisig's signed move» for a page's contract that answers Safe's selector (the 2026-11-15 review).
    public func summary(chainId: UInt64, to: String, value: UInt64, site: Bool = false, multisig: Bool = false) -> String {
        summary(chainId: chainId, to: to, wei: ABI.uint(value), site: site, multisig: multisig)
    }

    /// The call a multisig's move makes, read one level deep. A move that is itself a multisig's move is refused
    /// (Safe.execRefusal), and read level after level a page's nested one ran the signer out of stack before any check
    /// (the 2026-11-15 review): it stays a call the signer doesn't read.
    static func inner(_ data: Data) -> EVMCall {
        let call = decode(data)
        if case .multisigExec = call { return .contract(selector: "0x" + data.prefix(4).hex) }
        return call
    }

    /// `wei` as a 32-byte word: a multisig's move carries a uint256, past the 18.4 coins a UInt64 holds.
    private func summary(chainId: UInt64, to: String, wei: Data, site: Bool = false, multisig: Bool = false) -> String {
        let paid = wei.contains { $0 != 0 }
        let net = "on " + (EVMRPC.names[chainId] ?? "network \(chainId)")
        func short(_ a: String) -> String { a.count > 12 ? "\(a.prefix(6))…\(a.suffix(4))" : a }
        func units(_ word: Data, _ decimals: Int16) -> String {
            let whole = word.reduce(Decimal(0)) { $0 * 256 + Decimal($1) }
            return NSDecimalNumber(decimal: whole / pow(10, Int(decimals))).stringValue
        }
        let coins = "\(units(wei, 18)) \(EVMRPC.coin(chainId))"
        if case .plain = self { return "send \(coins) to \(short(to)) \(net)" }
        if unreadTarget(to: to, chainId: chainId, site: site, multisig: multisig) != nil {
            var what = "call the contract \(short(to)) \(net)"
            // What a multisig there would do is still said: its payees are asked about, and a person's own multisig the
            // signer hasn't signed for yet reads the same.
            if case .multisigExec(let target, let v, let d, _) = self {
                what += ", which the signer doesn't know as a multisig of yours, with what reads as a multisig's move: "
                    + EVMCall.inner(d).summary(chainId: chainId, to: target, wei: v)
            }
            return paid ? what + ", paying \(coins)" : what
        }
        // A token the signer can't name shows its raw units: an amount on the prompt, never none. The network's coin (v4's
        // zero currency) and its wrapped form (the one Uniswap's v2 router uses there) are named: 18 decimals, by design.
        func amount(_ word: Data, of token: String) -> String {
            let t = token.lowercased()
            if t == UniswapV4.native { return "\(units(word, 18)) \(EVMRPC.coin(chainId))" }
            if t == UniswapV2.on(chainId)?.weth { return "\(units(word, 18)) W\(EVMRPC.coin(chainId))" }
            if chainId == EVMRPC.tempo.chainId, let dollar = Tempo.stables.first(where: { $0.value == t })?.key { return "\(units(word, 6)) \(dollar)" }
            return EVMRPC.dollars[t].map { "\(units(word, EVMRPC.dollarDecimals(token))) \($0)" } ?? "\(units(word, 0)) units of the token \(short(token))"
        }
        func word(_ n: Decimal) -> Data { (try? ABI.word(n)) ?? Data(count: 32) }
        // What a swap trades, from its own calldata: the rate is the person's to judge, so both amounts are on the prompt.
        func trade(_ t: SwapTerms) -> String {
            let sold = t.amountIn.map { amount($0, of: t.sells ?? UniswapV4.native) } ?? coins
            return (t.exactIn ? "\(sold) for at least " : "at most \(sold) for ") + amount(t.amountOut, of: t.buys)
        }
        let venue = to.lowercased() == Tempo.exchange ? "on Tempo's exchange" : "on Uniswap \(net)"
        // Coins that go into a wrap or a native swap are its input, not a payment: said once, in the sentence.
        switch self {
        case .wrap: return "wrap \(coins) into W\(EVMRPC.coin(chainId)) \(net)"
        case .v4Swap(let s) where paid: return "swap \(coins) for at least \(amount(word(s.takeMin), of: s.takeCurrency)) on Uniswap v4 \(net), paying this wallet"
        case .swap(_, let t?) where t.amountIn == nil: return "swap \(trade(t)) \(venue), paying this wallet"
        // Several swaps in one multicall, or a path past what the signer reads: said, so no amount isn't taken for none asked.
        case .swap(_, nil): return "swap\(paid ? " \(coins)" : "") \(venue), paying this wallet. The signer can't read its amounts"
        default: break
        }
        let what = switch self {
        case .transfer(let recipient, let a): "send \(amount(a, of: to)) to \(short(recipient)) \(net)"
        case .approve(let spender, let a): "let \(short(spender)) spend exactly \(amount(a, of: to)) \(net)"
        case .increaseAllowance(let spender, let a): "let \(short(spender)) spend \(amount(a, of: to)) more \(net)"
        case .swap(_, let t?): "swap \(trade(t)) \(venue), paying this wallet"
        case .swap: "swap \(venue), paying this wallet"
        case .v4Swap(let s): "swap \(amount(word(s.amountIn), of: s.currencyIn)) for at least \(amount(word(s.takeMin), of: s.takeCurrency)) on Uniswap v4 \(net), paying this wallet"
        case .kyberSwap(let k): "swap \(amount((try? ABI.word(k.amount)) ?? Data(count: 32), of: k.srcToken)) on KyberSwap \(net) for at least "
            + "\(amount((try? ABI.word(k.minReturn)) ?? Data(count: 32), of: k.dstToken)), paying this wallet"
        case .permit2Approve(let token, let spender, let a, _): "let \(short(spender)) spend exactly \(amount(a, of: token)) through Permit2 \(net)"
        case .unwrap(let a): "unwrap \(units(a, 18)) W\(EVMRPC.coin(chainId)) of \(short(to)) into \(EVMRPC.coin(chainId)) \(net)"
        case .vault(_, let owner): "\(owner == nil ? "deposit into" : "withdraw from") the vault \(short(to)) \(net)"
        case .lending: "use the lending pool \(short(to)) \(net), for this wallet"
        case .nftTransfer(_, let recipient): "send NFTs of \(short(to)) to \(short(recipient)) \(net)"
        case .cctpBurn(let recipient, let domain, let a): "move \(units(a, 6)) USDC \(net) to \(recipient.map(short) ?? "?") on \(CCTP.chainName(domain)) through Circle's CCTP"
        case .oftSend(let recipient, let eid, let a, _, _):
            "move \(USDT0.on(chainId)?.oft == to.lowercased() ? "\(units(a, 6)) USDT" : "\(units(a, 0)) units of the token of \(short(to))") \(net) "
                + "to \(recipient.map(short) ?? "?") on \(USDT0.networkName(eid: eid)) through LayerZero"
        case .borrow(let asset, let a, _): "borrow \(amount(a, of: asset)) from the lending pool \(short(to)) \(net), a debt of this wallet's"
        case .repay(let asset, let a, _): a.allSatisfy({ $0 == 0xff }) ? "repay all of this wallet's \(EVMRPC.dollars[asset.lowercased()] ?? short(asset)) debt to \(short(to)) \(net)"
            : "repay \(amount(a, of: asset)) of this wallet's debt to \(short(to)) \(net)"
        case .multisigExec(let target, let v, let d, _):
            "carry out the multisig \(short(to))'s signed move: " + EVMCall.inner(d).summary(chainId: chainId, to: target, wei: v)
        case .contract where to.lowercased() == Tempo.feeManager: "pay Tempo's fees in USDC from now on"
        default: "call the contract \(short(to)) \(net)"
        }
        return paid ? what + ", paying \(coins)" : what
    }

    /// Whom a Uniswap v2 or v3 swap pays; nil for anything else.
    public var swapRecipient: String? { if case .swap(let r, _) = self { r } else { nil } }

    /// What this call takes from the wallet by a right to spend given before it: nil when it takes nothing that way, else
    /// the token and how much at most, each nil when the signer can't read it. For the automation wallet's budget, which
    /// counts the approval (Automation.Allowances): the call that spends must fit one that was counted.
    public func pulls(to: String, data: Data, chainId: UInt64) -> (token: String?, units: Decimal?)? {
        func units(_ word: Data) -> Decimal { word.reduce(Decimal()) { $0 * 256 + Decimal($1) } }
        let args = Data(data.dropFirst(4))
        switch self {
        case .swap(_, let terms?): return terms.sells.map { ($0.lowercased(), terms.amountIn.map(units)) }
        case .swap: return (nil, nil)
        case .v4Swap(let s): return s.currencyIn.lowercased() == UniswapV4.native ? nil : (s.currencyIn.lowercased(), s.settleMax)
        case .kyberSwap(let k): return k.srcToken.lowercased() == EVMSimulation.native ? nil : (k.srcToken.lowercased(), k.amount)
        // An ERC-4626 deposit(assets, receiver): the vault's own asset, which the call doesn't name.
        case .vault(_, nil): return (nil, ABI.decimal(in: args, word: 0))
        // Aave's supply and deposit(asset, amount, …); its withdraw (69328dec) takes nothing of the wallet's.
        case .lending: return data.prefix(4).hex == "69328dec" ? nil : (ABI.address(in: args, word: 0)?.lowercased(), ABI.decimal(in: args, word: 1))
        // «All of the debt» is the largest number: no amount to hold it to.
        case .repay(let asset, let a, _): return (asset.lowercased(), a.allSatisfy { $0 == 0xff } ? nil : units(a))
        case .contract:
            if Self.relayDepositID(to: to, data: data) != nil {
                return args.count == 128 ? (ABI.address(in: args, word: 1)?.lowercased(), ABI.decimal(in: args, word: 2)) : nil
            }
            // A call the signer can't read, at a contract that holds rights to spend (Relay's proxies, Tempo's exchange).
            return Self.knownSpenders(chainId: chainId).contains(to.lowercased()) ? (nil, nil) : nil
        default: return nil
        }
    }

    /// A swap: its rate is the person's to judge, so the signer asks about each one afresh, whatever session is open.
    public var swaps: Bool {
        switch self {
        case .swap, .v4Swap, .kyberSwap: true
        default: false
        }
    }

    /// An allowance none of ihatecrypto's own approvals reaches: ≥ 2⁹⁶ units (79 billion tokens of 18 decimals). Drainers
    /// ask for the maximum, 2¹²⁸ − 1 or 10³⁰ — past any balance; the old ≥ 2¹²⁸ line let the last two through.
    /// A dollar, whose decimals the signer knows, has a line of its own: a trillion of it (targetRefusal).
    /// ponytail: more than 79 billion of an 18-decimal token can't be approved in one go, and 2⁹⁶ − 1 units of a token with
    /// few decimals the signer doesn't know (WBTC's 8) still passes; compare with the balance if that matters.
    static func unlimited(_ amount: Data) -> Bool { amount.prefix(20).contains { $0 != 0 } }

    /// What EVM `calls` move out, into `flows`, or why they can't go under a card. What leaves the wallet itself (a transfer,
    /// coins, a send that burns its own tokens) counts as it goes. A contract pulls tokens only by the right to spend them, so
    /// a right given in this signature (approve, Permit2) counts in full — to a spender ihatecrypto knows, never more — and
    /// what that spender's own call pulls counts only for its payee. A call pulling by a right given before counts by its
    /// readable amount (a CCTP burn, a Relay deposit, USDT0's adapter); one that can't be read (a swap) goes only to a
    /// spender given its right here (earlier in the batch), and only under a swap's card (`payee` nil). The guard holds a readable
    /// swap's output to this wallet; a call to an unread swap contract (Relay's proxy) is bounded here only by what goes in.
    /// A right counts toward the card's own payee: whom it pays is the spender's call, checked where it's made.
    /// ponytail: a right left over from before to the same spender for another token isn't seen; exact approves keep none.
    /// `order`: the Relay orders the signer checked, by id.
    public static func cardFlows(_ chainId: UInt64, _ calls: [(to: String, value: UInt64, data: Data)], payee: String?, owner: String,
                                 order: (Data) -> RelayOrder?, into flows: inout [(asset: String, units: Decimal, to: String?)]) -> String? {
        let swap = payee == nil
        func units(_ word: Data) -> Decimal { word.reduce(Decimal()) { $0 * 256 + Decimal($1) } }
        func key(_ a: String) -> String { a.lowercased() }
        let known = EVMCall.knownSpenders(chainId: chainId)
        var grants: [(asset: String, units: Decimal, spender: String, permit2: Bool)] = []
        var pulled: [(asset: String, units: Decimal, to: String?)] = []
        // A pull counts as nothing only by a right given earlier in this signature: one given after it can't bound it.
        func pull(_ asset: String, _ amount: Decimal, _ to: String?, by: String) {
            pulled.append((asset, grants.contains { $0.spender == by } ? 0 : amount, to))
        }
        // The router Permit2 serves: reached through Permit2's own right when this signature gives the token's right to Permit2.
        func reaches(_ spender: String) -> Bool {
            grants.contains { $0.spender == spender }
                || (spender == UniswapV4.on(chainId)?.router.lowercased() && grants.contains { $0.spender == UniswapV4.permit2 && !$0.permit2 })
        }
        for c in calls {
            let to = key(c.to), call = EVMCall.decode(c.data)
            if c.value > 0 {
                if case .oftSend = call {
                    // LayerZero's fee: what it doesn't take goes back to `refund`, held to this wallet below.
                } else if c.data.isEmpty {
                    flows.append(("native", Decimal(c.value), to))
                } else if call.returnsCoins(to: to, value: c.value, chainId: chainId) {
                    if case .wrap = call { return "a wrap goes with it, which the card doesn't make." }
                    flows.append(("native", Decimal(c.value), nil))
                } else { return "coins go with a call the card doesn't make." }
            }
            if c.data.isEmpty { continue }
            switch call {
            case .transfer(let r, let a): flows.append((to, units(a), key(r)))
            case .approve(let s, let a):
                guard known.contains(key(s)) else { return "it lets \(s) spend, which the card doesn't." }
                grants.append((to, units(a), key(s), false))
            case .permit2Approve(let t, let s, let a, _):
                guard to == UniswapV4.permit2, known.contains(key(s)) else { return "it lets \(s) spend through Permit2, which the card doesn't." }
                grants.append((key(t), units(a), key(s), true))
            case .cctpBurn(let r?, _, let a):
                let args = Data(c.data.dropFirst(4))
                guard let token = ABI.address(in: args, word: 3) else { return "a CCTP burn of a coin the signer can't read goes with it." }
                pull(key(token), units(a), key(r), by: to)
            case .oftSend(let r?, _, let a, true, let refund):
                guard let d = USDT0.on(chainId), key(d.oft) == to, key(refund) == key(owner) else { return "a LayerZero send the card doesn't make goes with it." }
                if d.approves { pull(key(d.token), units(a), key(r), by: to) } else { flows.append((key(d.token), units(a), key(r))) }
            default:
                if let id = EVMCall.relayDepositID(to: to, data: c.data) {
                    // depositErc20(depositor, token, amount, id); the two-word one deposits all the right allows.
                    let args = Data(c.data.dropFirst(4))
                    guard let order = order(id), args.count == 4 * 32, let token = ABI.address(in: args, word: 1),
                          let amount = ABI.decimal(in: args, word: 2) else { return "a Relay deposit the signer can't count goes with it." }
                    pull(key(token), amount, order.recipient, by: to)
                } else if swap, c.value == 0, reaches(to), call.swaps || (Permit3009.relayProxies.contains(to) && call == .contract(selector: "0x" + c.data.prefix(4).hex)) {
                    // A swap, or the call Relay's proxy runs, which the signer can't read, bounded by its right above. Not
                    // any call there: a deposit, a burn or a vault's unread call at a spender given its right went as
                    // «fits the card» of a swap.
                } else if swap, c.value > 0, call.swaps {
                    // A native v4 swap, its coins counted above.
                } else { return "a call the card doesn't make goes with it." }
            }
        }
        // Permit2's own right to a token and Permit2's right for the router are one road: the larger of the two counts.
        let viaPermit2 = Set(grants.filter(\.permit2).map(\.asset))
        for g in grants where !viaPermit2.contains(g.asset) { flows.append((g.asset, g.units, payee)) }
        for asset in viaPermit2.sorted() {
            func sum(_ permit2: Bool) -> Decimal {
                grants.filter { $0.asset == asset && $0.permit2 == permit2 && (permit2 || $0.spender == UniswapV4.permit2) }.reduce(0) { $0 + $1.units }
            }
            let others = grants.filter { $0.asset == asset && !$0.permit2 && $0.spender != UniswapV4.permit2 }.reduce(Decimal()) { $0 + $1.units }
            flows.append((asset, max(sum(true), sum(false)) + others, payee))
        }
        flows += pulled
        return nil
    }

    /// Contracts ihatecrypto itself lets spend its tokens on a network: Uniswap's routers (v2, v3, and v4's with Permit2),
    /// Aave's pools, Morpho's vaults, Relay's depository and approval proxy (one address on every network, api.relay.link/chains
    /// 2026-10-03), Circle's CCTP TokenMessenger, USDT0's adapter on Ethereum, Tempo's exchange. An approve to any other spender
    /// needs it approved in person, like a recipient.
    public static func knownSpenders(chainId: UInt64) -> Set<String> {
        // Relay's depository and its approval proxies (v3, and v3.2 from 2026-10-26).
        var s = ["0x4cd00e387622c35bddb9b4c962c136462338bc31"] + Permit3009.relayProxies
        s += AaveV3.markets.filter { $0.rpc.chainId == chainId }.map(\.pool) + MorphoVault.vaults.filter { $0.rpc.chainId == chainId }.map(\.address)
        if CCTP.domain(chainId) != nil { s.append(CCTP.tokenMessenger) }
        if let usdt0 = USDT0.on(chainId), usdt0.approves { s.append(usdt0.oft) }
        if chainId == EVMRPC.tempo.chainId { s.append(Tempo.exchange) }
        if let uni = UniswapV3.on(chainId) { s.append(uni.router) }
        if let v2 = UniswapV2.on(chainId) { s.append(v2.router) }
        if chainId == EVMRPC.robinhood.chainId { s.append(UniswapV3.robinhoodRouter) }
        if let v4 = UniswapV4.on(chainId) { s += [v4.router, UniswapV4.permit2] }
        if KyberSwap.chains[chainId] != nil { s.append(KyberSwap.router) }
        return Set(s.map { $0.lowercased() })
    }

    /// Contracts ihatecrypto's own moves call with calldata the signer doesn't read: Relay's depository and approval proxies
    /// (a quote's call), Tempo's exchange and fee manager, Safe's factory. Uniswap's routers, Permit2, Aave and the rest get
    /// only calls the decoder reads from ihatecrypto; an unread one there (a site's) could spend what was approved to them.
    static let ownUnreadCallees: Set<String> = Set([RelayMulticallPermit.depository, Tempo.exchange, Tempo.feeManager, Safe.factory].map { $0.lowercased() })
        .union(Permit3009.relayProxies)

    /// The contract of a call the signer can't read, to be asked about in person, whoever asks for it (a site, the chat's
    /// `call`): nil when the call is read or is one of ihatecrypto's own. Coins sent along don't make a call read: «it
    /// pays that contract, so it's a recipient» had a multicall the decoder gives up on, with coins in it, asked about
    /// once as a money recipient and never again as a call (found porting the review to Windows, 2026-11-15). Nor does a
    /// call that names its own contract as the one it pays or lets spend: a page's contract that answers Permit2's
    /// selector with itself as the spender was a money recipient, kept, and never a call.
    /// `site`: the call is a page's, not one of ihatecrypto's own moves. Relay's approval proxies run whatever calls they
    /// are handed with what was approved to them, so a page's call to one is asked about like any other contract's (the
    /// 2026-11-13 review). The browser says so for its own window, and names the proxy among the recipients for the signer.
    /// `multisig`: `to` is a multisig this wallet signs for. Safe's execTransaction is a multisig's move only there: at any
    /// other address the same bytes are that contract's own call. Read as a multisig's at any address, a page's contract
    /// that answers Safe's selector was never asked about as a call, and a second one went inside the first one's session
    /// (the 2026-11-15 review).
    public func unreadTarget(to: String, chainId: UInt64, site: Bool = false, multisig: Bool = false) -> String? {
        let target = to.lowercased()
        // A protocol's call read by its selector alone (a swap, a vault, a claim…) is that protocol's only at its own
        // contract: at another, the selector is the contract's word for whatever it does — asked about like an unread call.
        if let own = ownContracts(chainId: chainId) { return own.contains(target) ? nil : target }
        switch self {
        // The same for a wrap and an unwrap: WETH's own only at the network's wrapped coin. At any contract they were
        // «read», so no one was asked and the automation wallet signed them uncounted (the 2026-11-13 review).
        case .wrap, .unwrap: return target == UniswapV2.on(chainId)?.weth ? nil : target
        case .multisigExec: return multisig ? nil : target
        default: break
        }
        guard case .contract = self else { return nil }
        if Self.ownUnreadCallees.contains(target), !(site && Permit3009.relayProxies.contains(target)) { return nil }
        return target
    }

    /// Who a signature of this call is asked about: the addresses it pays, and the contract whose call can't be read. An
    /// unread contract isn't among the paid for the coins sent along: asked about as a call each time, it isn't kept as
    /// a money recipient (kept, every later unread call there went unasked).
    public func asked(to: String, value: UInt64, chainId: UInt64, site: Bool = false, multisig: Bool = false) -> (paid: Set<String>, call: String?) {
        let call = unreadTarget(to: to, chainId: chainId, site: site, multisig: multisig)
        return (Set(payees(to: to, value: value, chainId: chainId).map { $0.lowercased() }).subtracting([call].compactMap { $0 }), call)
    }

    /// Where a call read by its protocol's selector is that protocol's own, on `chainId`: Uniswap's routers and Tempo's
    /// exchange for a swap, the v4 router, KyberSwap's, Morpho's vaults, Aave's pools, Merkl's distributor, Circle's
    /// TokenMessenger, USDT0's OFT, Permit2. nil: a call that isn't read that way. One list for all of them took a
    /// Uniswap swap sent to Relay's approval proxy (a known spender) for Uniswap's, and a page's was never asked about
    /// (the 2026-11-15 review).
    func ownContracts(chainId: UInt64) -> Set<String>? {
        func set(_ list: [String?]) -> Set<String> { Set(list.compactMap { $0?.lowercased() }) }
        return switch self {
        case .swap: set([UniswapV3.on(chainId)?.router, UniswapV2.on(chainId)?.router, chainId == EVMRPC.robinhood.chainId ? UniswapV3.robinhoodRouter : nil,
                         chainId == EVMRPC.tempo.chainId ? Tempo.exchange : nil])
        case .v4Swap: set([UniswapV4.on(chainId)?.router])
        case .kyberSwap: set([KyberSwap.chains[chainId] == nil ? nil : KyberSwap.router])
        case .vault: set(MorphoVault.vaults.filter { $0.rpc.chainId == chainId }.map(\.address))
        case .lending, .borrow, .repay: set(AaveV3.markets.filter { $0.rpc.chainId == chainId }.map(\.pool))
        case .claim: set([Merkl.distributor])
        case .cctpBurn: set([CCTP.domain(chainId) == nil ? nil : CCTP.tokenMessenger])
        case .oftSend: set([USDT0.on(chainId)?.oft])
        case .permit2Approve: set([UniswapV4.on(chainId) == nil ? nil : UniswapV4.permit2])
        default: nil
        }
    }

    /// What the contract called makes wrong with this call, beyond the call itself: Relay's depository takes only deposits
    /// naming this wallet as the depositor (depositNative, depositErc20 with or without an amount), and a Safe's
    /// execTransaction must be a plain payout (Safe.execRefusal) — the 2026-10-24 review.
    public static func targetRefusal(to: String, data: Data, sender: String) -> String? {
        // KyberSwap's router gets only the swap the signer reads (an exact approve to it goes to the token, not here).
        if to.lowercased() == KyberSwap.router, KyberSwap.decode(data) == nil {
            return "A call to KyberSwap's router that isn't the swap ihatecrypto reads. ihatecrypto only swaps there."
        }
        if to.lowercased() == RelayMulticallPermit.depository {
            let selector = data.prefix(4).hex
            guard relayDeposits[selector] != nil else { return "A call to Relay's depository that isn't a deposit. ihatecrypto only deposits there." }
            guard relayDepositID(to: to, data: data) != nil else { return "A Relay deposit with more or less data than a deposit has: the order it names can't be read." }
            // depositErc20 without an amount takes all that was approved to the depository: nothing here holds that to its order.
            guard relayDeposits[selector] != 3 else { return "A Relay deposit that names no amount takes all that was approved. ihatecrypto deposits only a named amount." }
            guard ABI.address(in: Data(data.dropFirst(4)), word: 0)?.lowercased() == sender.lowercased() else {
                return "The Relay deposit names someone else as the depositor."
            }
        }
        // Tempo's fee manager and exchange and Safe's factory get calls no one is asked about (ownUnreadCallees), and the
        // prompt says what ihatecrypto does there: so each takes only that one call (the 2026-11-13 review).
        let args = Data(data.dropFirst(4))
        switch to.lowercased() {
        case Tempo.feeManager where data != (try? Tempo.setUserToken(EVMRPC.tempoUSDC)):
            return "A call to Tempo's fee manager that doesn't set this wallet's fees to USDC. ihatecrypto only does that there."
        case Tempo.exchange:
            // Its own swap, by its selector: a Uniswap selector decodes as a swap too, and would be named one of Tempo's.
            guard data.prefix(4).hex == "f8856c0f", case .swap = decode(data) else {
                return "A call to Tempo's exchange that isn't a swap of an exact amount. ihatecrypto only swaps there."
            }
        case Safe.factory where data.prefix(4) != Safe.selector("createProxyWithNonce(address,bytes,uint256)") || ABI.address(in: args, word: 0)?.lowercased() != Safe.singleton:
            return "A call to Safe's factory that doesn't make a multisig from Safe's own code. ihatecrypto only makes multisigs there."
        default: break
        }
        // A dollar's «exact» allowance of a trillion or more is unlimited in all but name: 2⁹⁶ − 1 units of a 6-decimal
        // dollar is under `unlimited`'s line and 79 sextillion dollars, «exactly» that on the prompt (the 2026-11-15
        // review). Only where the signer knows the token's decimals.
        func tooMuch(_ amount: Data, of token: String) -> Bool {
            let t = token.lowercased(), dollar = EVMRPC.dollars[t] != nil
            guard dollar || Tempo.stables.values.contains(t) || USDT0.deployments.values.contains(where: { $0.token.lowercased() == t }) else { return false }
            return amount.reduce(Decimal()) { $0 * 256 + Decimal($1) } >= pow(10, (dollar ? Int(EVMRPC.dollarDecimals(t)) : 6) + 12)
        }
        let much = switch decode(data) {
        case .approve(_, let a), .increaseAllowance(_, let a): tooMuch(a, of: to)
        case .permit2Approve(let token, _, let a, _): tooMuch(a, of: token)
        default: false
        }
        if much { return "Unlimited token spending approval — the drainers' main trick. ihatecrypto only approves exact amounts." }
        // An approve of nothing is a revoke only exactly as long as it is. With data after it, it isn't one the signer can
        // read, and it isn't asked about as a call either: on an NFT the same bytes hand token 0 to the spender.
        if data.prefix(4).hex == "095ea7b3", args.count != 64, case .approve(_, let a) = decode(data), a.allSatisfy({ $0 == 0 }) {
            return "An approval of zero with data after it isn't a revoke ihatecrypto can read. Refused."
        }
        return Safe.execRefusal(data, safe: to)
    }

    /// The Relay order id a call into Relay's depository deposits for: its last word (depositNative, both depositErc20) —
    /// of exactly the words that deposit has. The depository reads the id at its own place and ignores anything after
    /// it, so with one more word at the end the signer checked the order named there while the money went to the one
    /// before it, someone else's (found 2026-11-13).
    public static func relayDepositID(to: String, data: Data) -> Data? {
        guard to.lowercased() == RelayMulticallPermit.depository, let words = relayDeposits[data.prefix(4).hex], data.count == 4 + words * 32 else { return nil }
        return Data(data.suffix(32))
    }

    /// Relay's deposits by selector, with how many words each one's arguments are.
    static let relayDeposits: [String: Int] = Dictionary(uniqueKeysWithValues: [("depositNative(address,bytes32)", 2),
        ("depositErc20(address,address,uint256,bytes32)", 4), ("depositErc20(address,address,bytes32)", 3)]
        .map { (Keccak.hash256(Data($0.0.utf8)).prefix(4).hex, $0.1) })

    /// Why a deposit into Relay's depository isn't the one its order names, or nil. The order says the coin and how much,
    /// and Relay's own deposit carries exactly that (three live quotes, 2026-11-13): another coin or amount for the same
    /// order would leave the difference in the depository (the 2026-11-13 review). depositErc20 without an amount is
    /// refused before this (targetRefusal).
    /// ponytail: the order's network isn't compared with the transaction's. A deposit on another one names an order Relay
    /// doesn't fill there, so it comes back as a refund; map Relay's network names to chain ids if that ever pays someone.
    public static func relayDepositProblem(to: String, value: UInt64, data: Data, order: RelayOrder) -> String? {
        guard relayDepositID(to: to, data: data) != nil else { return nil }
        let args = Data(data.dropFirst(4)), native = args.count == 64
        let currency = native ? "0x" + String(repeating: "0", count: 40) : ABI.address(in: args, word: 1)?.lowercased() ?? ""
        let amount = native ? Decimal(value) : args.count == 128 ? ABI.decimal(in: args, word: 2) : nil
        guard currency == order.inputCurrency.lowercased() else { return "The Relay deposit is in \(currency), the order it names takes \(order.inputCurrency)." }
        if !native, value > 0 { return "Coins go with a Relay deposit of a token: the depository would keep them." }
        if let amount, amount != Decimal(string: order.inputAmount) {
            return "The Relay deposit is \(NSDecimalNumber(decimal: amount).stringValue) units, the order it names takes \(order.inputAmount)."
        }
        return nil
    }

    /// Who gets money, or the right to spend it, from this call: `to` when it carries coins (unless they come straight back,
    /// `returnsCoins`), a token's or NFT's recipient, and a spender that isn't one of `knownSpenders`. The signer signs only
    /// when each is the wallet's own or approved in person.
    public func payees(to: String, value: UInt64, chainId: UInt64) -> [String] {
        var out = value > 0 && !returnsCoins(to: to, value: value, chainId: chainId) ? [to] : []
        switch self {
        case .transfer(let r, _), .nftTransfer(_, let r): out.append(r)
        // Someone else's tokens this wallet may spend, sent on: whoever gets them is a payee too.
        case .transferFrom(_, let r, _): out.append(r)
        // What CCTP mints goes to its recipient: this wallet, or an address allowed in person.
        case .cctpBurn(let r?, _, _): out.append(r)
        // What an OFT sends goes to its recipient on the other network, and the fee it didn't need to `refund`.
        case .oftSend(let r?, _, _, _, let refund): out += [r, refund]
        // What the multisig pays out: the coins it sends (a word past 64 bits pays `target` too) and its call's own payees.
        case .multisigExec(let target, let v, let d, _):
            let coins = ABI.uint(in: v, word: 0)
            if coins != 0 { out.append(target) }
            out += EVMCall.inner(d).payees(to: target, value: 0, chainId: chainId)
        // approve(spender, 0) is an ERC-20 revoke, or an NFT's token id 0 handed over (ERC-721 shares the selector): its
        // spender is always one to allow, unless it's nobody (the zero address clears an NFT's approval).
        case .approve(let s, _):
            if s.lowercased() != "0x" + String(repeating: "0", count: 40), !Self.knownSpenders(chainId: chainId).contains(s.lowercased()) { out.append(s) }
        // An increase or a Permit2 allowance of zero gives nobody anything: no one to allow for it.
        case .increaseAllowance(let s, let a), .permit2Approve(_, let s, let a, _):
            if a.contains(where: { $0 != 0 }), !Self.knownSpenders(chainId: chainId).contains(s.lowercased()) { out.append(s) }
        default: break
        }
        return out
    }

    /// Coins sent with this call that come back to the sender, so `to` isn't paid: a wrap by the network's own WETH (the one
    /// Uniswap's v2 router uses there), or a v4 swap of the network's coin through its Universal Router whose input is exactly
    /// that value (SETTLE_ALL in the zero currency; the router keeps nothing over, TAKE_ALL pays the caller).
    public func returnsCoins(to: String, value: UInt64, chainId: UInt64) -> Bool {
        switch self {
        case .wrap: to.lowercased() == UniswapV2.on(chainId)?.weth
        case .v4Swap(let s): to.lowercased() == UniswapV4.on(chainId)?.router && s.currencyIn == UniswapV4.native
            && s.amountIn == Decimal(value) && s.settleMax == s.amountIn
        // A plain send through one of USDT0's own OFTs: the value is LayerZero's message fee, and what it doesn't take
        // goes to `refund`, a payee of its own.
        case .oftSend(_, _, _, let plain, _): plain && USDT0.on(chainId)?.oft == to.lowercased()
        default: false
        }
    }

    /// Coins sent with this call that the wallet doesn't hold afterwards in a form worth the same: all but a wrap by the
    /// network's own WETH and LayerZero's fee on a plain OFT send (what it doesn't take goes to `refund`, a payee of its
    /// own). A v4 swap of the network's coin pays the caller too (`returnsCoins`: its router isn't paid), but at whatever
    /// rate its calldata names. Counted as coming back, the automation wallet's ETH went into a v4 swap for dust with no
    /// one asked and nothing taken from its day or week (the 2026-11-15 review). For that wallet's budget.
    public func spendsCoins(to: String, value: UInt64, chainId: UInt64) -> Bool {
        guard value > 0 else { return false }
        if case .v4Swap = self { return true }
        return !returnsCoins(to: to, value: value, chainId: chainId)
    }

    /// Why this must not be signed, or nil. `sender` is the user's own address; `chainId` the network, which lets a v4 swap
    /// run a hook Uniswap's registry vouches for there (UniswapV4.allowsHooks): without it, no hook at all.
    public func refusal(sender: String, chainId: UInt64? = nil) -> String? {
        // MSG_SENDER pays the caller on SwapRouter02; on another contract it is address 1, where the output is lost to everyone.
        if case .swap(let recipient, _) = self, recipient.lowercased() != sender.lowercased(), recipient.lowercased() != Self.msgSender {
            return "The swap would pay \(recipient), not this wallet."
        }
        if case .lending(let beneficiary) = self, beneficiary.lowercased() != sender.lowercased() {
            return "The lending pool would credit \(beneficiary), not this wallet."
        }
        if case .v4Swap(let swap) = self, let why = UniswapV4.refusal(swap, chainId: chainId) { return why }
        if case .kyberSwap(let swap) = self, let why = KyberSwap.refusal(swap, sender: sender) { return why }
        if case .multisigExec(_, _, _, let operation) = self, operation != 0 {
            return "A multisig move by DELEGATECALL runs another contract's code as the multisig. Refused."
        }
        if case .cctpBurn(nil, _, _) = self { return "The CCTP burn mints to an account that isn't an EVM address. ihatecrypto mints only to EVM addresses." }
        if case .oftSend(nil, _, _, _, _) = self { return "The LayerZero send can't be read, or pays an account that isn't an EVM address. ihatecrypto sends only to EVM addresses." }
        if case .oftSend(_, _, _, false, _) = self { return "The LayerZero send carries options or a message, which can pay someone else on the other network. ihatecrypto sends only plain ones." }
        if case .borrow(_, _, let owner) = self, owner.lowercased() != sender.lowercased() { return "The borrow would put the debt on \(owner), not this wallet." }
        if case .repay(_, _, let owner) = self, owner.lowercased() != sender.lowercased() { return "The repay would pay \(owner)'s debt, not this wallet's." }
        if case .permit2Approve(_, _, let amount, let expiration) = self {
            if Self.unlimited(amount) { return "Unlimited spending through Permit2 — the drainers' main trick. ihatecrypto only approves exact amounts." }
            if expiration > UInt64(Date().timeIntervalSince1970) + 86_400 { return "A Permit2 approval for longer than a day. ihatecrypto approves for the one swap only." }
        }
        if case .claim(let recipients) = self, let other = recipients.first(where: { $0.lowercased() != sender.lowercased() }) ?? (recipients.isEmpty ? "nobody" : nil) {
            return "The rewards claim would pay \(other), not this wallet."
        }
        if case .vault(let receiver, let owner) = self {
            if receiver.lowercased() != sender.lowercased() { return "The vault would credit \(receiver), not this wallet." }
            if let owner, owner.lowercased() != sender.lowercased() { return "The vault call spends shares of \(owner), not this wallet's." }
        }
        return switch self {
        case .approve(_, let a) where Self.unlimited(a), .increaseAllowance(_, let a) where Self.unlimited(a):
            "Unlimited token spending approval — the drainers' main trick. ihatecrypto only approves exact amounts."
        case .setApprovalForAll(_, true):
            "Rights to all your NFTs in this contract (setApprovalForAll) — an NFT drainer trick. Refused."
        case .delegation(let to, true):
            "Lets \(to) manage your positions or move your tokens in this contract (credit delegation, an authorization, an operator). Refused."
        case .permit:
            "A permit call grants approval to spend your tokens. Refused."
        case .transferFrom(let from, _, _) where from.lowercased() == sender.lowercased():
            "transferFrom from your address in your name — this is how tokens are pulled through an existing approval. Refused."
        default:
            nil
        }
    }
}

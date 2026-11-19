/// What each network's own coin is wrapped into (WETH9 and its copies): the routers' WETH9(), checked on-chain when each
/// network was added (UniswapV2, UniswapV3), the simulation's wrap reading and the app's list of genuine tokens.
public enum WrappedCoin {
    /// WETH on Base and Optimism (the OP Stack's predeploy).
    public static let opStack = "0x4200000000000000000000000000000000000006"
    public static let ethereum = "0xc02aaa39b223fe8d0a0e5c4f27ead9083c756cc2"
    public static let arbitrum = "0x82af49447d8a07e3bd95bd0d56f35241523fbab1"
    /// WPOL.
    public static let polygon = "0x0d500b1d8e8ef31e21c99d1db9a6444d3adf1270"
    public static let robinhood = "0x0bd7d308f8e1639fab988df18a8011f41eacad73"
    /// WHYPE.
    public static let hyperEVM = "0x5555555555555555555555555555555555555555"
    /// WBNB.
    public static let bnb = "0xbb4cdb9cbd36b01bd1cbaebf2de08d9173bc095c"
}

/// Circle's USDC on the EVM networks more than one module names (the rest: EVMNetwork's own `usdc`).
public enum EVMUSDC {
    public static let base = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"
    public static let arbitrum = "0xaf88d065e77c8cc2239327c5edb3a432268e5831"
    public static let ethereum = "0xa0b86991c6218b36c1d19d4a2e9eb0ce3606eb48"
    public static let optimism = "0x0b2c639c533813f4aa9d7837caf62653d097ff85"
    public static let polygon = "0x3c499c542cef5e3811e1192ce70d8cc03d5c3359"
}

/// EVM addresses more than one module names.
public enum EVMAddress {
    /// The zero address: «no address», and how Relay, Uniswap v4 and Safe write the network's own coin.
    public static let zero = "0x0000000000000000000000000000000000000000"
}

/// Dollar tokens on networks other than the three in EVMUSDC that more than one module names.
public enum EVMDollar {
    /// Tempo's stablecoins (TIP-20, fees paid in them).
    public static let tempoUSDC = "0x20c000000000000000000000b9537d11c60e8b50"
    public static let tempoPathUSD = "0x20c0000000000000000000000000000000000000"
    public static let tempoUSDT0 = "0x20c00000000000000000000014f22ca97301eb73"
    /// USD₮0 on HyperEVM (LayerZero's OFT).
    public static let hyperEVMUSDT0 = "0xb8ce59fc3717ada4c02eadf9682a9e934f625ebb"
    public static let hyperEVMUSDC = "0xb88339cb7199b77e23db6e890353e22632ba630f"
    /// Binance-Peg USDC on BNB Chain: 18 decimals, not 6.
    public static let bnbUSDC = "0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d"
    public static let ethereumUSDT = "0xdac17f958d2ee523a2206206994597c13d831ec7"
    public static let arbitrumUSDT = "0xfd086bc7cd5c481dcc9c85ebe478a1c0b69fcbb9"
    /// Ethena's USDe: the same address on every EVM network it's on.
    public static let usde = "0x5d3a1ff2b6bab83b63cd9ad0787074081a52ef34"
    /// Robinhood Chain's dollar (Paxos' Global Dollar).
    public static let robinhoodUSDG = "0x5fc5360d0400a0fd4f2af552add042d716f1d168"
}

/// Relay's EVM contracts more than one module names.
public enum RelayContract {
    /// Relay's depository on the EVM networks: where a deposit for an order lands.
    public static let depository = "0x4cd00e387622c35bddb9b4c962c136462338bc31"
}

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

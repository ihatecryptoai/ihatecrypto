/// Token mints on Solana that more than one module names.
public enum SolanaMint {
    /// Circle's USDC.
    public static let usdc = "EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"
    /// Tether's USDT.
    public static let usdt = "Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB"
    /// Wrapped SOL: how SOL stands in a token account, a swap or a lending reserve.
    public static let wsol = "So11111111111111111111111111111111111111112"
}

/// Solana's token programs.
public enum SolanaProgram {
    /// The System program: SOL transfers and account creation; also how Relay and Kamino write «no token» (native SOL).
    public static let system = "11111111111111111111111111111111"
    public static let computeBudget = "ComputeBudget111111111111111111111111111111"
    public static let token = "TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA"
    public static let token2022 = "TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb"
}

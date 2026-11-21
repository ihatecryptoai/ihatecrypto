/// Where a person checks a move: the explorers ihatecrypto links to.
public enum Explorer {
    public static func solanaTx(_ signature: String) -> String { "https://solscan.io/tx/\(signature)" }
    public static func solanaAccount(_ address: String) -> String { "https://solscan.io/account/\(address)" }
    public static func nearTx(_ hash: String) -> String { "https://nearblocks.io/txns/\(hash)" }
    public static func bitcoinTx(_ id: String) -> String { "https://mempool.space/tx/\(id)" }
    public static func bitcoinAddress(_ address: String) -> String { "https://mempool.space/address/\(address)" }
    public static func layerZero(_ hash: String) -> String { "https://layerzeroscan.com/tx/\(hash)" }
    public static func relay(_ requestId: String) -> String { "https://relay.link/transaction/\(requestId)" }
    public static func nearIntents(_ deposit: String) -> String { "https://explorer.near-intents.org/transactions/\(deposit)" }
}

// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ihatecrypto",
    // en.lproj/InfoPlist.strings (the app's display name) makes SwiftPM ask for a default language.
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        // For the Xcode project (project.yml) that builds ihatecrypto.app and its signing service.
        .library(name: "IhatecryptoKit", targets: [
            "IhatecryptoCore", "LLMCore", "LLMCatalog", "WalletCore", "TxGuard", "GuardJev", "SignerAPI", "HyperliquidSigning", "SolanaChain",
            "TradeExecution", "ExecutionCore", "DeFiJupiterLend", "JupiterSwap", "EVMChain", "DeFiKamino", "DeFiYields", "Ledger",
            "LLMNearAI", "AgentAPIKit", "HelperAPI", "LLMClaudeCode",
        ]),
        .library(name: "IhatecryptoSignerKit", targets: ["XPCPeer", "SignerAPI", "WalletCore", "TxGuard", "HyperliquidSigning", "SolanaChain", "EVMChain"]),
        .library(name: "IhatecryptoHelperKit", targets: ["XPCPeer", "HelperAPI", "LLMClaudeCode"]),
    ],
    dependencies: [
        // Both by revision, the version beside it: a tag can be moved upstream, and the rebuild that checks a release
        // (verify-release.sh) would follow it (the 2026-11-13 review). Sparkle's binary comes by the checksum in its
        // Package.swift at that revision. A new version: its tag's commit here and in Xcode/project.yml.
        // libsecp256k1 from Bitcoin Core: secp256k1 keys and recoverable ECDSA for EVM and Hyperliquid signatures.
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1", revision: "ba04e9db3567bf345af7334b8e9be5727a73cc42"),  // 0.25.1
        // Updates for the copy from the site (Updater.swift). Declared here too, so `swift build` and the Xcode
        // project resolve the same packages and stop rewriting Package.resolved over each other.
        .package(url: "https://github.com/sparkle-project/Sparkle", revision: "ab7d71291238df6e0492143b120c9b696a35f603"),  // 2.10.1
    ],
    targets: [
        // Model access: one protocol in Core, one folder per way to connect, Catalog lists them all.
        .target(name: "LLMCore", path: "Sources/LLM/Core"),
        .target(name: "LLMAPIKey", dependencies: ["LLMCore"], path: "Sources/LLM/APIKey"),
        .target(name: "LLMOpenRouter", dependencies: ["LLMCore", "LLMAPIKey"], path: "Sources/LLM/OpenRouter"),
        .target(name: "LLMChatGPT", dependencies: ["LLMCore"], path: "Sources/LLM/ChatGPT"),
        .target(name: "LLMClaudeCode", dependencies: ["LLMCore", "HelperAPI"], path: "Sources/LLM/ClaudeCode"),
        .target(name: "LLMAnthropic", dependencies: ["LLMCore"], path: "Sources/LLM/Anthropic"),
        .target(name: "LLMApple", dependencies: ["LLMCore"], path: "Sources/LLM/Apple"),
        .target(name: "LLMNearAI", dependencies: ["LLMCore", "LLMAPIKey"], path: "Sources/LLM/NearAI"),
        .target(
            name: "LLMCatalog",
            dependencies: ["LLMCore", "LLMAPIKey", "LLMOpenRouter", "LLMChatGPT", "LLMClaudeCode", "LLMAnthropic", "LLMApple", "LLMNearAI"],
            path: "Sources/LLM/Catalog"
        ),
        .executableTarget(name: "LLMCheck", dependencies: ["LLMCatalog", "LLMCore", "LLMNearAI", "IhatecryptoCore", "TradeExecution"], path: "Sources/LLM/Check"),

        // Keys and signatures: BIP-39, derivation, Keccak, EIP-712. Knows nothing about protocols or UI.
        .target(name: "WalletCore", dependencies: [.product(name: "P256K", package: "swift-secp256k1"),
                                                   .product(name: "libsecp256k1", package: "swift-secp256k1")], path: "Sources/Wallet/Core"),
        // Hyperliquid wire format and signing, checked against the official Python SDK vectors.
        .target(name: "HyperliquidSigning", dependencies: ["WalletCore"], path: "Sources/Protocols/Hyperliquid"),
        .target(name: "SolanaChain", dependencies: ["WalletCore"], path: "Sources/Chains/Solana"),
        .target(name: "EVMChain", dependencies: ["WalletCore", .product(name: "P256K", package: "swift-secp256k1")], path: "Sources/Chains/EVM"),
        // Write-before-send journal; later the approval envelope and step states.
        .target(name: "ExecutionCore", path: "Sources/Execution", exclude: ["Trade"]),
        .target(name: "JupiterSwap", dependencies: ["WalletCore", "SolanaChain"], path: "Sources/Protocols/Jupiter"),
        .target(name: "OneClickKit", dependencies: ["WalletCore"], path: "Sources/Protocols/OneClick"),
        .target(name: "AgentAPIKit", dependencies: ["WalletCore"], path: "Sources/Protocols/AgentAPI"),
        .target(name: "RelayBridge", dependencies: ["SolanaChain", "WalletCore"], path: "Sources/Protocols/Relay"),
        // DeFi: one folder per protocol. Jupiter Lend Earn first.
        .target(name: "DeFiJupiterLend", dependencies: ["WalletCore"], path: "Sources/DeFi/JupiterLend"),
        .target(name: "DeFiKamino", dependencies: ["WalletCore"], path: "Sources/DeFi/Kamino"),
        // Where money earns now across the DeFi modules: lending, liquid staking, Hyperliquid's HLP.
        .target(name: "DeFiYields", dependencies: ["DeFiJupiterLend", "DeFiKamino", "HyperliquidSigning"], path: "Sources/DeFi/Yields"),
        // Runs an approved plan: bridge, leverage, entry, stop and take, through whichever signer holds the keys.
        .target(name: "TradeExecution", dependencies: ["IhatecryptoCore", "ExecutionCore", "HyperliquidSigning", "SolanaChain", "EVMChain", "RelayBridge", "TxGuard", "WalletCore",
                                                       "DeFiJupiterLend", "JupiterSwap", "DeFiKamino", "DeFiYields", "OneClickKit", "SignerAPI"],
                path: "Sources/Execution/Trade"),
        // Last check before signing: allowed programs, recipients bound to an approved quote, simulated balances.
        .target(name: "TxGuard", dependencies: ["SolanaChain", "HyperliquidSigning"], path: "Sources/Guard/Core"),
        // Signing process: the XPC protocol shared by the app and Signer, and the service itself
        // (built as an .xpc by project.yml; the SwiftPM target only compile-checks it).
        .target(name: "SignerAPI", dependencies: ["WalletCore", "HyperliquidSigning"], path: "Sources/Signer/API"),
        // Who may connect to the signer or the helper: the app they're built into, signed by their own team.
        .target(name: "XPCPeer", path: "Sources/XPCPeer"),
        .executableTarget(name: "IhatecryptoSigner", dependencies: ["XPCPeer", "SignerAPI", "WalletCore", "TxGuard", "HyperliquidSigning", "SolanaChain", "EVMChain"],
                          path: "Sources/Signer/Service"),
        // The helper outside the App Sandbox: the XPC protocol and the service itself (built as an .xpc by project.yml;
        // the SwiftPM target only compile-checks it). It runs Claude Code for the sandboxed app.
        .target(name: "HelperAPI", path: "Sources/Helper/API"),
        .executableTarget(name: "IhatecryptoHelper", dependencies: ["XPCPeer", "HelperAPI", "LLMClaudeCode"], path: "Sources/Helper/Service"),
        // A Ledger over USB (or its emulator over TCP): the Ethereum and Solana apps sign what the guard let through.
        .target(name: "Ledger", dependencies: ["WalletCore", "EVMChain", "SolanaChain", "HyperliquidSigning", "TxGuard", "TradeExecution", "SignerAPI"],
                path: "Sources/Wallet/Ledger"),
        // Jev (TypeSafe via OpenRouter) as an extra classifier for untrusted text; it can only add problems.
        .target(name: "GuardJev", dependencies: ["TxGuard"], path: "Sources/Guard/Jev"),
        .executableTarget(
            name: "WalletCheck",
            dependencies: ["WalletCore", "HyperliquidSigning", "SolanaChain", "JupiterSwap", "OneClickKit", "IhatecryptoCore", "ExecutionCore", "TxGuard", "GuardJev", "DeFiJupiterLend", "RelayBridge", "EVMChain", "TradeExecution", "DeFiKamino", "DeFiYields", "Ledger", "SignerAPI"],
            path: "Sources/Wallet/Check"
        ),

        // Trading plan: knows only the LLMClient protocol, not the providers.
        .target(name: "IhatecryptoCore", dependencies: ["LLMCore", "WalletCore", "OneClickKit", "RelayBridge", "HyperliquidSigning"]),
        .executableTarget(
            name: "IhatecryptoApp",
            dependencies: ["IhatecryptoCore", "LLMCore", "LLMCatalog", "LLMClaudeCode", "LLMNearAI", "AgentAPIKit", "HelperAPI", "WalletCore", "TxGuard", "GuardJev", "SignerAPI", "HyperliquidSigning", "SolanaChain",
                           "TradeExecution", "ExecutionCore", "DeFiJupiterLend", "JupiterSwap", "EVMChain", "DeFiKamino", "DeFiYields", "Ledger",
                           .product(name: "Sparkle", package: "Sparkle")],
            // Fonts, logos, sounds and the stories are bundled by the Xcode project; `swift run` shows the system font and lettered
            // circles instead.
            exclude: ["Fonts", "Logos", "Sounds", "WhatsNew"],
            // The local debug API (DebugAPI.swift) is in `swift run` and the copies build-app.sh makes, never in a release.
            swiftSettings: [.defaultIsolation(MainActor.self), .define("DEBUG_API")]
        ),

        .testTarget(name: "IhatecryptoCoreTests", dependencies: ["IhatecryptoCore", "LLMCore"]),
        // The window's own logic that needs no window: the profile menu's accounts, Settings › Modules' rows.
        .testTarget(name: "IhatecryptoAppTests", dependencies: ["IhatecryptoApp", "IhatecryptoCore", "LLMCore", "LLMCatalog", "DeFiJupiterLend"],
                    swiftSettings: [.defaultIsolation(MainActor.self)]),
        .testTarget(name: "DeFiTests", dependencies: ["DeFiYields"]),
        // The signing process's own rules (its limits), on settings kept in memory: a test never touches the Keychain.
        .testTarget(name: "SignerTests", dependencies: ["IhatecryptoSigner", "SignerAPI", "XPCPeer"]),
        .testTarget(name: "WalletTests", dependencies: ["AgentAPIKit", "WalletCore", "HyperliquidSigning", "SolanaChain", "ExecutionCore", "TxGuard", "EVMChain", "TradeExecution", "SignerAPI", "Ledger", "OneClickKit", "RelayBridge", "IhatecryptoCore", "GuardJev", "JupiterSwap", "DeFiKamino"]),
        .testTarget(
            name: "LLMTests",
            dependencies: ["LLMCore", "LLMAPIKey", "LLMOpenRouter", "LLMChatGPT", "LLMClaudeCode", "LLMAnthropic", "LLMApple", "LLMCatalog", "LLMNearAI"],
            resources: [.copy("Fixtures")]
        ),
    ]
)

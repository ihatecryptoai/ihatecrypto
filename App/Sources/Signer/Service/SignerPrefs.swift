import Foundation
import Security

/// The signer's settings — the wallets' list (each one's addresses, test or not), which one signs and its addresses,
/// the session length, the trading keys' switches — in the data-protection Keychain, not in the sandbox's preferences
/// file: anything on the Mac that can write that file could name its own address «ours», mark the main wallet a test
/// one (no new-address prompt) or stretch the session past what Touch ID allowed. Read once into memory: there is one
/// signer process. The first run of this version takes what the file held.
final class SignerPrefs: @unchecked Sendable {
    static let shared = SignerPrefs()

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.ihatecrypto.prefs",
            kSecAttrAccount as String: "prefs",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The keys the preferences file held before; nothing else of it is read. Not the session length: the file could
    /// name 30 minutes no one chose, so it starts at the standard minute and the person picks again (the 2026-11-13 review).
    /// Nor the trading keys' switches: a file another program wrote turned a Hyperliquid trading key on, and its cancels
    /// and closes then went with no one asked. A key starts off, and turning it on asks in person (the 2026-11-15 review).
    static func carried(_ key: String) -> Bool {
        ["wallets", "activeWallet", "solana", "evm", "near"].contains(key)
    }

    private let lock = NSLock()
    private var cache: [String: Any]?

    init() {}

    #if DEBUG
    /// Tests only, and only in a Debug build: the values live in this object, the Keychain is never read or written.
    /// Nothing outside the process reaches it: no launch flag or environment variable makes the signer use one.
    private var inMemory = false
    init(inMemory values: [String: Any]) { (cache, inMemory) = (values, true) }
    #endif

    /// nil: the Keychain didn't answer (it does after the first unlock); nothing is trusted or written, the next call
    /// reads again.
    private func load() -> [String: Any]? {
        if let cache { return cache }
        var q = Self.query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecSuccess, let data = out as? Data,
           let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            cache = values
            return values
        }
        guard status == errSecItemNotFound else { return nil }
        // Taken once as it is. What a change made to it earlier could skip is checked where it's used: «our address»
        // against the key at every signature (Signer.vouch), a test wallet by its seed opening without a prompt.
        // Its own domain only: `dictionaryRepresentation()` merges in the global one, which any process of the user can
        // write (`defaults write -g evm …`) without touching the signer's container.
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain) ?? [:]
        let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
            ?? UserDefaults.standard.dictionaryRepresentation().filter { global[$0.key] == nil }
        let old = own.filter { Self.carried($0.key) }
        save(old)
        return old
    }

    /// False when the Keychain didn't take it: then the cache keeps what is stored, not what wasn't.
    @discardableResult private func save(_ values: [String: Any]) -> Bool {
        #if DEBUG
        if inMemory { cache = values; return true }
        #endif
        guard let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0) else { return false }
        var status = SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = Self.query
            q[kSecValueData as String] = data
            // Readable while the screen is locked, after the first unlock: a task's status read then still finds the wallets.
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { cache = nil; return false }
        cache = values
        return true
    }

    func object(forKey key: String) -> Any? { lock.withLock { load()?[key] } }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    func dictionaryRepresentation() -> [String: Any] { lock.withLock { load() ?? [:] } }

    /// nil removes the key, as UserDefaults does. False: not stored (the Keychain didn't answer or refused).
    @discardableResult func set(_ value: Any?, forKey key: String) -> Bool {
        lock.withLock {
            guard var values = load() else { return false }
            values[key] = value
            return save(values)
        }
    }

    func removeObject(forKey key: String) { set(nil, forKey: key) }
}

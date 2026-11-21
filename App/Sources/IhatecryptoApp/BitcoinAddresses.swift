import ExecutionCore
import Foundation
import TradeExecution
import WalletCore

/// Which of the wallet's Bitcoin receive addresses (m/84'/0'/0'/0/i) are handed out and seen used, kept per wallet.
nonisolated struct BitcoinBook: Codable, Equatable, Sendable {
    /// The receive address «my bitcoin address» shows: it moves on once something arrived there.
    var shown: UInt32 = 0
    /// Addresses 0 ..< used have had a transaction (found by the board or the gap scan).
    var used: UInt32 = 1
}

/// Read once per file: LocalStore.load flushes and reads the disk, and the places are asked for every refresh.
private var books: [String: BitcoinBook] = [:]
private var derived: (key: String, places: [BitcoinPlace])?
/// Wallets whose addresses past the used ones were looked at this launch, and the one being looked at now (scanBitcoinGap).
private var scanned: Set<String> = []
private var scanning: Set<String> = []

extension Workspace {
    var bitcoinBook: BitcoinBook {
        get {
            let name = Self.scoped("bitcoin-addresses")
            if let b = books[name] { return b }
            let b: BitcoinBook = LocalStore.load(name + ".json") ?? BitcoinBook()
            books[name] = b
            return b
        }
        set {
            let name = Self.scoped("bitcoin-addresses")
            books[name] = newValue
            LocalStore.save(newValue, name + ".json")
        }
    }

    /// What a read found, kept with what's there: the larger of each, so the board and the gap scan never undo each other.
    func noteBitcoinBook(shown: UInt32? = nil, used: UInt32? = nil) {
        var book = bitcoinBook
        book.shown = max(book.shown, shown ?? 0)
        book.used = max(book.used, used ?? 0)
        if book != bitcoinBook { bitcoinBook = book }
    }

    /// A removed wallet's book goes with it: a new wallet under its id starts at the first address.
    static func forgetBitcoinBook(_ id: String) {
        let name = scoped("bitcoin-addresses", id)
        books[name] = nil
        derived = nil
        // The same phrase imported again looks past its first address again.
        scanned = []
        LocalStore.remove(name + ".json")
    }

    /// The wallet's Bitcoin addresses to read and spend from: the first (buys and change) through the furthest one handed
    /// out or seen used. Only the first while the account key isn't known (a wallet before receive addresses, until its
    /// next Bitcoin command asks the signer once).
    var bitcoinPlaces: [BitcoinPlace] {
        guard let first = bitcoinAddress else { return [] }
        guard let xpub = bitcoinXpub.flatMap(BitcoinXpub.init(hex:)) else { return [BitcoinPlace(first, index: 0)] }
        let book = bitcoinBook, count = max(book.shown + 1, book.used)
        let key = "\(xpub.hex)/\(count)"
        if let d = derived, d.key == key { return d.places }
        // The account key must give the first address the signer named: otherwise only that one is used.
        guard let addresses = try? xpub.receive(0..<count), addresses.first == first else { return [BitcoinPlace(first, index: 0)] }
        let places = addresses.enumerated().map { BitcoinPlace($0.element, index: UInt32($0.offset)) }
        derived = (key, places)
        return places
    }

    /// The address to give for a deposit: the shown one, or the next with no transaction yet once something arrived there.
    /// The first address while the account key is unknown, or the network doesn't answer.
    func receiveBitcoinPlace() async throws -> BitcoinPlace {
        let first = try await ownBitcoinAddress()
        // The account key must give the first address the signer named, or its next addresses mightn't be the wallet's.
        guard let xpub = bitcoinXpub.flatMap(BitcoinXpub.init(hex:)), (try? xpub.receive(0..<1).first) == first else { return BitcoinPlace(first, index: 0) }
        var k = bitcoinBook.shown
        while k < 1_000, let a = try? xpub.receive(k..<k + 1).first, (try? await Esplora.used(a)) == true { k += 1 }
        noteBitcoinBook(shown: k, used: k)
        guard let address = try? xpub.receive(k..<k + 1).first else { return BitcoinPlace(first, index: 0) }
        return BitcoinPlace(address, index: k)
    }

    /// The waiting sends «Speed up» can replace (Executor.bumpable), the lowest fee rate first.
    var bitcoinBumpable: [Esplora.Waiting] { bitcoinAddress.map { Executor.bumpable(bitcoinWaiting, first: $0) } ?? [] }

    /// The wallet's own Bitcoin sends still waiting, as «In transit» rows: each with «Speed up».
    var bitcoinTransit: [Journal.Entry] {
        bitcoinWaiting.map { Journal.Entry(chain: "bitcoin", id: $0.id, kind: .signed, note: "\(BitcoinAccount.btc($0.out)) BTC sent, tx \($0.id)") }
    }

    /// Once a launch per wallet: the addresses past the last used one, until ten in a row had nothing (BIP-44's gap, kept
    /// short). Another wallet with the same phrase (Sparrow, Electrum) may have handed them out.
    func scanBitcoinGap() async {
        guard let xpub = bitcoinXpub.flatMap(BitcoinXpub.init(hex:)), !scanned.contains(xpub.hex), scanning.insert(xpub.hex).inserted else { return }
        defer { scanning.remove(xpub.hex) }
        var k = bitcoinBook.used, empty = 0, used = bitcoinBook.used
        while empty < 10, k < 1_000 {
            // A server that doesn't answer: tried again at the next refresh, the launch's scan not spent on it.
            guard let a = try? xpub.receive(k..<k + 1).first, let had = try? await Esplora.used(a) else { noteBitcoinBook(used: used); return }
            if had { used = k + 1; empty = 0 } else { empty += 1 }
            k += 1
        }
        scanned.insert(xpub.hex)
        noteBitcoinBook(used: used)
    }
}

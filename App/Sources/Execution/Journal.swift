import Foundation

/// Append-only log of everything signed. An entry is written and flushed to disk before the transaction
/// is broadcast, keyed by an id known in advance (Solana signature, Hyperliquid nonce, 1Click deposit
/// address). After a crash, `unresolved()` lists what must be checked on chain instead of being resent.
/// ponytail: one JSON line per event in a file; move to SQLite when the app needs queries over history.
public struct Journal: Sendable {
    public struct Entry: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case signed, confirmed, failed, expired, settled }

        public let at: Date
        public let chain: String
        public let id: String
        public let kind: Kind
        public let note: String

        public init(at: Date = Date(), chain: String, id: String, kind: Kind, note: String = "") {
            self.at = at
            self.chain = chain
            self.id = id
            self.kind = kind
            self.note = note
        }
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    /// One append at a time in this process: a chain's landing task and the next step's executor write to the same file,
    /// and a line that landed inside another's couldn't be read by anyone.
    private static let writing = NSLock()

    public func append(_ entry: Entry) throws {
        try Self.writing.withLock { try write(entry) }
    }

    private func write(_ entry: Entry) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var line = try encoder.encode(entry)
        line.append(0x0a)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        // A line a crash cut short has no newline: this entry starts a line of its own, not the torn one's tail (glued on,
        // it couldn't be read either).
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0a]) { line.insert(0x0a, at: 0) }
        }
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// A line that can't be read is left out, not thrown: one cut short by a crash or a power loss mid-write made the
    /// whole journal unreadable, and its readers took «can't read» for «nothing was sent» — a bridge on its way gone from
    /// the list, a funded order cancelled, «Try again» on a move that went out (the 2026-11-18 audit). A torn `signed`
    /// line is of a transaction that was never broadcast (the entry is flushed first), and a torn later line leaves its
    /// transaction `signed`: unresolved, to be checked on chain.
    public func entries() throws -> [Entry] {
        guard let data = FileManager.default.contents(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0a).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }

    /// Signed, but no later confirmed/failed/expired/settled entry for the same chain and id. In file order.
    public func unresolved() throws -> [Entry] {
        var latest: [String: Entry] = [:]
        var order: [String] = []
        for entry in try entries() {
            let key = "\(entry.chain)|\(entry.id)"
            if latest[key] == nil { order.append(key) }
            latest[key] = entry
        }
        return order.compactMap { latest[$0] }.filter { $0.kind == .signed }
    }

    /// What went through: confirmed, or settled where it landed — each with the note and the time it was signed with, and
    /// the id an explorer knows it by (a swap with no gas of ours landed under the sponsor's signature). In file order.
    /// Steps that move no money aren't counted, so a refusal after one of them is still a refusal the user may try again:
    /// an approve, a Permit2 allowance, a cleared allowance or a revoke on its own (an EIP-7702 batch «Approve … + …»
    /// moves its call's money), and on Hyperliquid anything but a fill or a transfer — leverage, fee approval, referral
    /// code, a cancel, a stop resting on the book.
    public func wentThrough() throws -> [Entry] {
        var latest: [String: Entry] = [:], signed: [String: Entry] = [:]
        var order: [String] = []
        for entry in try entries() {
            let key = "\(entry.chain)|\(entry.id)"
            if latest[key] == nil { order.append(key) }
            latest[key] = entry
            if entry.kind == .signed { signed[key] = entry }
        }
        return order.compactMap { key in
            guard let e = latest[key], e.kind == .confirmed || e.kind == .settled else { return nil }
            let s = signed[key] ?? e, note = s.note.lowercased()
            if ["approve", "permit2:", "clear ", "revoke"].contains(where: note.hasPrefix), !note.contains(" + ") { return nil }
            if e.chain == "hyperliquid", !e.note.hasPrefix("filled"),
               !["sendasset", "usdclasstransfer", "send ", "hlp "].contains(where: note.hasPrefix) { return nil }
            let landed = e.chain == "solana" && e.note.hasPrefix("transaction ") ? String(e.note.dropFirst(12)) : e.id
            return Entry(at: s.at, chain: e.chain, id: landed, kind: e.kind, note: s.note)
        }
    }

    /// Money on its way between networks: a bridge order (Relay's, 1Click's, a CCTP burn, a USDT0 send on LayerZero)
    /// signed within `within` and not yet settled, refunded or failed. The newest first.
    public func inTransit(within: TimeInterval = 86_400, now: Date = Date()) throws -> [Entry] {
        try unresolved().filter { ["relay", "1click", "cctp", "layerzero"].contains($0.chain) && now.timeIntervalSince($0.at) < within }.reversed()
    }
}

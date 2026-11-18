import Foundation

/// eth_signTypedData_v4 as sites send it, parsed and hashed here rather than trusted from the page.
/// Only flat structs (what logins use); anything nested is refused, and token spending permissions (Permit, Permit2
/// and their kin), Hyperliquid's own actions and payments by signature are recognised so they can be refused outright.
public struct TypedData: Sendable {
    public let primaryType: String
    public let domainName: String
    public let chainId: String
    /// The domain's verifyingContract, lowercased, or "".
    public var verifyingContract = ""
    /// name, type and the value as shown, in the order the site declared them.
    public let fields: [(name: String, type: String, value: String)]
    public let digest: Data

    static let permitTypes: Set<String> = [
        "Permit", "PermitSingle", "PermitBatch", "PermitTransferFrom", "PermitBatchTransferFrom",
        "PermitWitnessTransferFrom", "PermitBatchWitnessTransferFrom", "PermitForAll",
    ]

    /// A signature that lets someone else spend the user's tokens: the drainers' favourite.
    public var isTokenPermission: Bool {
        if Self.permitTypes.contains(primaryType) || primaryType.lowercased().contains("permit") { return true }
        let names = Set(fields.map { $0.name.lowercased() })
        return names.contains("spender") || (names.contains("operator") && names.contains("approved"))
    }

    /// EIP-3009: USDC and its kin move by a signed message that whoever holds it submits.
    static let authorizations: Set<String> = ["TransferWithAuthorization", "ReceiveWithAuthorization"]
    static let payeeNames: Set<String> = ["to", "recipient", "destination", "receiver", "beneficiary", "dst"]

    /// Why a site's typed data isn't signed, or nil. Besides spending permissions: Hyperliquid's own actions — its
    /// user-signed ones (Withdraw, UsdSend, SpotSend, ApproveAgent…, domain «HyperliquidSignTransaction») and the L1
    /// «Agent» that signs an action's hash blind — which the main key, the Hyperliquid account's own, signs only in
    /// ihatecrypto's guarded steps; EIP-3009 transfers by signature; any struct that names a payee and an amount.
    /// `refusal`, and, given the wallet's own address, any struct that names someone else's address beside an amount,
    /// whatever its fields are called: a site's own order or payment kind can call its payee «taker» or «dest». An
    /// address that is this wallet's, the zero address or the verifying contract isn't someone else.
    public func refusal(owner: String?) -> String? {
        if let refusal { return refusal }
        // What the site named goes into the refusal cleaned and cut (`plain`): the browser writes it into the chat, where
        // the model reads it as ihatecrypto's own line (the 2026-11-15 review).
        let shown = shownType
        func name(_ f: (name: String, type: String, value: String)) -> String { Self.ident(f.name, 30) }
        // Bytes signed to run as this wallet (a meta-transaction's functionSignature, a forwarded call's data) can be any call.
        if let call = fields.first(where: { $0.type == "bytes" }) {
            return "\(shown) carries «\(name(call))», data to run as this wallet. ihatecrypto doesn't sign that for a site."
        }
        guard fields.count <= Self.shownFields else { return "\(shown) has \(fields.count) fields, more than the prompt can show. ihatecrypto doesn't sign it." }
        guard let owner = owner?.lowercased() else { return nil }
        // Someone else: any address but this wallet's and the verifying contract's — the zero address too, which is anyone
        // (an open order). Beside it, any number that isn't a nonce, a time or a choice may be the amount (the 2026-10-24
        // review: «total», «amt» and «num» passed a list of amount words).
        // An address is one whatever type the site gave it: a 32-byte word or a text that holds one counted as no one,
        // so «taker: bytes32» beside an amount signed (the 2026-11-15 review's second look).
        let others = fields.enumerated().filter { _, f in Self.address(f.type, f.value).map { ![owner, verifyingContract].contains($0) } == true }
        // A right given by a yes, no amount at all (research E-2): Morpho's Authorization(authorizer, authorized,
        // isAuthorized…) and Compound's (owner, manager, isAllowed…) let someone else manage the wallet's positions.
        // A false is a revoke and signs.
        if let other = others.first?.element, let flag = fields.first(where: { $0.type == "bool" && ["1", "true"].contains($0.value) }) {
            return "\(shown) gives \(Self.address(other.type, other.value) ?? "") («\(name(other))») rights over your account («\(name(flag))»): Morpho's and Compound's "
                + "Authorization work like this. ihatecrypto doesn't sign it for a site."
        }
        // The amount is another field than the address: a 32-byte word that holds an address is a number too.
        let found = others.lazy.compactMap { o in
            fields.enumerated().first { i, f in i != o.offset && Self.number(f.type, f.value) && !Self.notAnAmount(f.name) }.map { (o.element, $0.element) }
        }.first
        guard let (other, amount) = found else { return nil }
        return "\(shown) names \(Self.address(other.type, other.value) ?? "") («\(name(other))») beside a number («\(name(amount))»): a signature like that can move money. ihatecrypto doesn't sign it for a site."
    }

    /// A value that may be an amount: an integer that isn't zero, and — a site's own contract reads its own struct as it
    /// likes — a 32-byte word that isn't zero or a text that is a decimal number. Only uint… was looked at, so a
    /// «bytes32 amount» or a «string amount» beside someone else's address signed (the 2026-11-15 review).
    /// ponytail: a bytes32 id or hash beside someone else's address is refused with them, whatever it is called but a
    /// nonce or a salt; add hash words to `notAnAmount` for bytes32 if a real login trips on it.
    static func number(_ type: String, _ value: String) -> Bool {
        if type.hasPrefix("uint") || type.hasPrefix("int") { return value != "0" }
        if type == "bytes32" { return value.contains { !"0xX".contains($0) } }
        // A text that is a number however it is written: «5», «0x0f4240», «1e6», «1,000,000». Not any text of those
        // letters: «CAFE10» or «Dec 1» is a word, and a login that carries one still signs.
        guard type == "string" else { return false }
        let text = value.trimmingCharacters(in: .whitespaces)
        let written = text.wholeMatch(of: /0[xX][0-9a-fA-F]+|[0-9][0-9.,_ ]*([eE][+\-]?[0-9]+)?/) != nil
        return written && text.drop { "0xX".contains($0) }.contains { $0.isHexDigit && $0 != "0" }
    }

    /// The address a field holds, lowercase, whatever its type says: an `address`, a 32-byte word that is one padded
    /// (twelve zero bytes, then twenty that aren't all zero) or a text that is one. nil: none.
    /// A 160-bit integer is one too, by its size. ponytail: a payee written as a uint256, or as a 32-byte word with the
    /// address at its start, is still no one: any number could be one (SECURITY.md's Known limits).
    static func address(_ type: String, _ value: String) -> String? {
        let v = value.lowercased()
        if type == "address" { return v }
        if type == "uint160" { return (try? word(value)).flatMap { $0.contains { $0 != 0 } ? "0x" + $0.suffix(20).hex : nil } }
        // «0x» or none: a 32-byte word is hashed from its hex either way (value(_:type:)).
        let hex = v.hasPrefix("0x") ? String(v.dropFirst(2)) : v
        guard hex.allSatisfy(\.isHexDigit) else { return nil }
        if type == "string", v.hasPrefix("0x"), hex.count == 40 { return v }
        if type == "bytes32", hex.count == 64, hex.prefix(24).allSatisfy({ $0 == "0" }), hex.suffix(40).contains(where: { $0 != "0" }) { return "0x" + hex.suffix(40) }
        return nil
    }

    /// Digits with at most one point between them, the whole text: «20», «0.5». Not what `Decimal(string:)` takes, which
    /// reads the number a text starts with and drops the rest.
    static func decimal(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (1...2).contains(parts.count) && parts.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }
    }

    /// A number's name that says it is a nonce, a time or a choice, by its whole words: «validAfter», «sigDeadline»,
    /// «chainId». Matched anywhere in the name, «validAmount» and «timelyValue» passed as times (the 2026-11-13 review);
    /// a name with an amount's word in it is never one of these.
    public static func notAnAmount(_ name: String) -> Bool {
        var words: [String] = [], word = ""
        for c in name {
            if !c.isLetter || (c.isUppercase && word.last?.isLowercase == true) { if !word.isEmpty { words.append(word.lowercased()) }; word = "" }
            if c.isLetter { word.append(c) }
        }
        if !word.isEmpty { words.append(word.lowercased()) }
        if words.contains(where: ["amount", "amt", "value", "total", "qty", "quantity", "price", "sum", "units", "wad"].contains) { return false }
        let times = ["after", "before", "until", "from", "to", "at", "since", "time"]
        return words.enumerated().contains { i, w in
            ["nonce", "deadline", "salt", "version", "choice", "time", "timestamp", "chainid"].contains(w) || w.hasPrefix("expir")
                || (w == "chain" && words.dropFirst(i + 1).first == "id")
                || (w == "valid" && words.dropFirst(i + 1).first.map(times.contains) == true)
        }
    }

    /// The prompt shows every field; one with more than this many is refused rather than half shown.
    static let shownFields = 16

    public var refusal: String? {
        let shown = shownType   // the checks read the site's own word, the refusals print it cleaned
        // ERC-4337's EntryPoints (v0.6, v0.7, v0.8; Batch7702.entryPoints, which this module can't import): a wallet
        // delegated to an account contract (EIP-7702) does whatever a user operation signed for one says.
        let entryPoints: Set<String> = ["0x5ff137d4b0fdcd49dca30c7cf57e578a026d2789", "0x0000000071727de22e5e9d8baf0edac6f37da032",
                                        "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"]
        if entryPoints.contains(verifyingContract) || domainName == "ERC4337" || primaryType.contains("UserOperation") {
            return "\(shown): an ERC-4337 user operation — it would run any calls from this wallet. ihatecrypto doesn't sign these."
        }
        // A Safe multisig's own types: a move, or a message the multisig then vouches for (EIP-1271) — a permit's hash
        // wrapped in one lets a site spend the multisig's tokens. Moves out of a multisig are signed only in ihatecrypto's own
        // steps (signSafeMove), never for a site.
        if primaryType == "SafeTx" || primaryType == "SafeMessage" {
            return "\(shown): a signature for a Safe multisig. ihatecrypto signs a multisig's moves only in its own steps, never for a site."
        }
        if isTokenPermission {
            return "\(shown): this is permission to spend your tokens (Permit) — the drainers' main trick. ihatecrypto doesn't sign these."
        }
        if domainName == "HyperliquidSignTransaction" || (domainName == "Exchange" && primaryType == "Agent") {
            return "\(shown): a Hyperliquid action signed with your main key (a withdrawal, a transfer, a key approval). ihatecrypto signs those only in its own steps, never for a site."
        }
        if Self.authorizations.contains(primaryType) {
            return "\(shown): moves your tokens by signature (EIP-3009). ihatecrypto doesn't sign that for a site."
        }
        let names = fields.map { $0.name.lowercased() }
        if let payee = names.first(where: Self.payeeNames.contains), names.contains(where: { $0 == "value" || $0 == "wad" || $0.contains("amount") }) {
            return "\(shown) sends an amount to its «\(payee)»: ihatecrypto doesn't sign payments as typed data."
        }
        return nil
    }

    /// Someone else's words as one line of a prompt, a card or the chat: text that can't draw a line of its own (breaks,
    /// controls and bidi marks dropped, AddressCheck.hidden) and doesn't run on: a cut one ends in «…». The one rule for
    /// the signer's prompt, the browser's card and what a refusal leaves in the chat: the card drew a page's strings as
    /// sent, so a line break in a type's name was a second line there and none on the prompt (the 2026-11-15 review).
    public static func plain(_ s: String, _ n: Int) -> String {
        // Scalars are cut too: one letter under thousands of combining marks is a single character, of any height.
        // Blanks that take a letter's room (braille's, Hangul's fillers) are dropped, and every kind of space is one plain
        // space, runs of them one: a row of wide spaces wrapped a value onto a line of its own, like a second field.
        let blank: Set<UInt32> = [0x2800, 0x3164, 0x115F, 0x1160, 0xFFA0]
        var kept: [Unicode.Scalar] = []
        for u in s.unicodeScalars where !AddressCheck.hidden(u) && !blank.contains(u.value) {
            let space = u.properties.generalCategory == .spaceSeparator
            if space, kept.last == " " { continue }
            kept.append(space ? " " : u)
        }
        var scalars = Array(kept.prefix(n * 4 + 1))
        let over = scalars.count > n * 4
        if over { scalars.removeLast() }
        let t = String(String.UnicodeScalarView(scalars))
        return t.count > n ? t.prefix(n) + "…" : over ? t + "…" : t
    }

    /// The type and the site's name for itself, as every surface shows them.
    public var shownType: String { Self.ident(primaryType, 60) }

    /// A type's or a field's name as shown: an identifier in EIP-712, so its ASCII letters, digits and «_» only. Whole
    /// words of a page's (a quote mark, a sentence) went into the chat line a refusal leaves, which the model reads as
    /// ihatecrypto's own (the 2026-11-15 review's second look).
    public static func ident(_ s: String, _ n: Int) -> String {
        plain(String(String.UnicodeScalarView(s.unicodeScalars.filter { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) })), n)
    }
    public var shownDomain: String { Self.plain(domainName, 60) }

    /// Each field as «name: value». `value`: how much of a value is shown, the prompt's 70 or what a card has room for.
    public func lines(value: Int = 70) -> [String] {
        fields.prefix(Self.shownFields).map { "\(Self.ident($0.name, 30)): \(Self.plain($0.value, value))" }
    }

    /// The Touch ID prompt's text: the type, the site's name for itself and the fields with their values (`plain`).
    public var prompt: String {
        // What passed `refusal` is still a kind ihatecrypto can't read: the site's own word for it is all there is.
        (["sign \(shownType) for «\(shownDomain)»", "ihatecrypto can't tell what this signature allows. Sign only if you trust this site."] + lines())
            .joined(separator: "\n")
    }

    public static func parse(_ json: Data) throws -> TypedData {
        guard let j = try JSONSerialization.jsonObject(with: json) as? [String: Any],
              let types = j["types"] as? [String: [[String: String]]], let primary = j["primaryType"] as? String,
              let domain = j["domain"] as? [String: Any], let message = j["message"] as? [String: Any],
              let declared = types[primary] else { throw WalletError("Unreadable typed data.") }
        let domainType = types["EIP712Domain"] ?? ["name", "version", "chainId", "verifyingContract", "salt"].compactMap { key in
            domain[key].map { _ in ["name": key, "type": ["chainId": "uint256", "verifyingContract": "address", "salt": "bytes32"][key] ?? "string"] }
        }
        func fields(_ declared: [[String: String]], _ values: [String: Any]) throws -> [EIP712.Field] {
            try declared.map { d in
                guard let name = d["name"], let type = d["type"] else { throw WalletError("A field without a name or type.") }
                guard types[type] == nil, !type.hasSuffix("]") else { throw WalletError("ihatecrypto doesn't sign nested typed data (\(plain(type, 30))) yet.") }
                return EIP712.Field(name, type, try value(values[name], type: type))
            }
        }
        let domainFields = try fields(domainType, domain)
        let messageFields = try fields(declared, message)
        let shown = declared.map { d in (d["name"] ?? "", d["type"] ?? "", describe(message[d["name"] ?? ""])) }
        var typed = TypedData(primaryType: primary, domainName: domain["name"] as? String ?? "", chainId: describe(domain["chainId"]),
                              fields: shown, digest: try EIP712.digest(domain: domainFields, type: primary, message: messageFields))
        typed.verifyingContract = (domain["verifyingContract"] as? String ?? "").lowercased()
        return typed
    }

    static func describe(_ v: Any?) -> String {
        switch v {
        case let s as String: s
        case let n as NSNumber: n.stringValue
        case nil: "—"
        default: "\(v!)"
        }
    }

    static func value(_ v: Any?, type: String) throws -> EIP712.Value {
        switch type {
        case "string": return .string(v as? String ?? "")
        case "address":
            guard let a = v as? String else { throw WalletError("No address.") }
            return .address(a)
        case "bool": return .bool(v as? Bool ?? ((v as? String) == "true"))
        case "bytes32":
            guard let s = v as? String, let d = Data(hex: s), d.count == 32 else { throw WalletError("Invalid bytes32.") }
            return .bytes32(d)
        case "bytes":
            guard let s = v as? String, let d = Data(hex: s) else { throw WalletError("Invalid bytes.") }
            return .bytes32(Keccak.hash256(d))
        case let t where t.hasPrefix("uint"):
            return .bytes32(try word(v))
        default:
            throw WalletError("ihatecrypto doesn't sign type \(plain(type, 30)) yet.")
        }
    }

    /// An unsigned integer as a 32-byte big-endian word, from a JSON number, decimal or 0x-hex string.
    public static func word(_ v: Any?) throws -> Data {
        var text = (v as? String) ?? (v as? NSNumber)?.stringValue ?? ""
        if text.hasPrefix("0x") {
            text.removeFirst(2)
            guard let d = Data(hex: String(repeating: "0", count: text.count % 2) + text), d.count <= 32 else { throw WalletError("Number out of uint256 range.") }
            return Data(count: 32 - d.count) + d
        }
        // The digits 0–9 and nothing else: `isNumber` also takes a digit with an invisible mark on it (a joiner, an
        // accent) and other scripts' numerals, which were then dropped or read — the number hashed wasn't the one a
        // prompt showed from the same text (the 2026-11-10 review).
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { throw WalletError("Not a number: \(plain(text, 30)).") }
        var bytes = [UInt8](repeating: 0, count: 32)
        for digit in text.utf8.map({ Int($0) - 48 }) {
            // bytes = bytes × 10 + digit, big-endian
            var carry = digit
            for i in (0..<32).reversed() {
                let x = Int(bytes[i]) * 10 + carry
                bytes[i] = UInt8(x & 0xff)
                carry = x >> 8
            }
            guard carry == 0 else { throw WalletError("Number out of uint256 range.") }
        }
        return Data(bytes)
    }
}

/// EIP-191 personal_sign: what «Sign-In with Ethereum» and most site logins ask for.
public enum PersonalMessage {
    public static func digest(_ message: Data) -> Data {
        Keccak.hash256(Data("\u{19}Ethereum Signed Message:\n\(message.count)".utf8) + message)
    }

    /// 32 raw bytes are a hash, not text: signing one blind can authorise anything.
    public static func isBlindHash(_ message: Data) -> Bool {
        message.count == 32 && String(data: message, encoding: .utf8).map { $0.unicodeScalars.contains { $0.value < 0x20 } } != false
    }

    /// The Touch ID prompt for text a site asks to sign (personal_sign, Solana's signMessage): the first `shown`
    /// characters. A longer text says its whole length on the first line, before the site's text so nothing in it can
    /// move that line, and ends in «…» where it was cut.
    public static func prompt(_ text: String, shown: Int = 160) -> String {
        guard text.count > shown else { return "sign text for a site:\n" + text }
        return "sign text for a site (\(text.count) characters, the first \(shown) shown):\n" + text.prefix(shown) + "…"
    }
}

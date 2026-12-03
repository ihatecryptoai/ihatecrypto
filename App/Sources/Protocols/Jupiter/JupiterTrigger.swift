import Foundation
import WalletCore

/// Jupiter's on-chain limit orders (Trigger v1, program j1o2qR…, «Jupiter Limit Order V2»): the coins put in wait in the
/// order's own account, a PDA of the wallet (["order", maker, id]), and Jupiter's keepers fill the whole order when the
/// pool rate reaches it, paying `takingAmount` less its 0.1% (0.03% on stablecoin pairs) to the wallet. Cancelling, a
/// transaction of the wallet's own, returns what's left. Keyless at api.jup.ag; Jupiter takes 5 USD an order at least.
/// Its successor (Trigger v2) keeps the money in a custodial vault off-chain, which the guard rightly refuses — so it isn't
/// used, as with DCA (JupiterRecurring).
public enum JupiterTrigger {
    static let base = "https://api.jup.ag/trigger/v1"
    /// The least an order may put in, in dollars (Jupiter's «input mint making amount must be at least 5 USD»).
    public static let minimumUSD: Decimal = 5
    /// Jupiter's cut of what a fill brings: 10 bps, 3 on a pair of stablecoins (its docs; a fill read 2026-12-04 kept
    /// 119999356 of 119999356633, 0.1%).
    public static func feeBps(stablePair: Bool) -> Int { stablePair ? 3 : 10 }

    public struct Order: Sendable, Equatable {
        public let key: String
        public let inputMint: String
        public let outputMint: String
        /// Raw units: what was put in and what it asks for, and what of each is left.
        public let making: UInt64
        public let taking: UInt64
        public let remainingMaking: UInt64
        public let expiresAt: Date?
        public let createdAt: Date?
    }

    /// Unsigned transaction opening an order: `making` raw units of `input` for at least `taking` raw units of `output`,
    /// at no slippage (Jupiter's «Exact»), until `expiresAt`. Returns the order's account too.
    public static func createOrder(maker: String, input: String, output: String, making: UInt64, taking: UInt64,
                                   expiresAt: Date?) async throws -> (order: String, wire: Data) {
        var params: [String: Any] = ["makingAmount": "\(making)", "takingAmount": "\(taking)", "slippageBps": "0"]
        if let expiresAt { params["expiredAt"] = "\(Int(expiresAt.timeIntervalSince1970))" }
        let j = try await post("createOrder", ["inputMint": input, "outputMint": output, "maker": maker, "payer": maker,
                                               "params": params, "computeUnitPrice": "auto", "wrapAndUnwrapSol": true])
        guard let order = j["order"] as? String, let wire = (j["transaction"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
            throw JupiterError(message: "Jupiter built no order transaction.")
        }
        return (order, wire)
    }

    /// Unsigned transaction closing `order`: what it hasn't spent and its rent come back to `maker`.
    public static func cancelOrder(maker: String, order: String) async throws -> Data {
        let j = try await post("cancelOrder", ["maker": maker, "order": order, "computeUnitPrice": "auto"])
        guard let wire = (j["transaction"] as? String).flatMap({ Data(base64Encoded: $0) }) else {
            throw JupiterError(message: "Jupiter built no cancel transaction.")
        }
        return wire
    }

    /// The wallet's open orders, newest first.
    public static func orders(user: String) async throws -> [Order] {
        var all: [Order] = []
        for page in 1...5 {
            let url = URL(string: "\(base)/getTriggerOrders?user=\(user)&orderStatus=active&page=\(page)")!
            let j = try await RPCRetry.run({ try await URLSession.shared.data(from: url) }) { data, status -> [String: Any] in
                guard status == 200, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw RPCRetry.Again(status == 429 || status >= 500, JupiterError(data, status))
                }
                return j
            }
            all += (j["orders"] as? [[String: Any]] ?? []).compactMap(order)
            if page >= (j["totalPages"] as? Int ?? 0) { break }
        }
        return all.sorted { ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast) }
    }

    static func order(_ o: [String: Any]) -> Order? {
        func raw(_ key: String) -> UInt64 { UInt64(o[key] as? String ?? "") ?? 0 }
        func date(_ key: String) -> Date? {
            (o[key] as? String).flatMap { s in
                (try? Date(s, strategy: .iso8601)) ?? {
                    let f = ISO8601DateFormatter()
                    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    return f.date(from: s)
                }()
            }
                ?? (o[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                ?? (o[key] as? String).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
        }
        guard let key = o["orderKey"] as? String, let input = o["inputMint"] as? String, let output = o["outputMint"] as? String else { return nil }
        return Order(key: key, inputMint: input, outputMint: output, making: raw("rawMakingAmount"), taking: raw("rawTakingAmount"),
                     remainingMaking: raw("rawRemainingMakingAmount"), expiresAt: date("expiredAt"), createdAt: date("createdAt"))
    }

    private static func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(base)/\(path)")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // A throttle (5 requests in 10 s keyless, shared with every Jupiter read) or a gateway's 5xx is asked again;
        // Jupiter's own refusal («at least 5 USD») is said in its words.
        return try await RPCRetry.run({ try await URLSession.shared.data(for: request) }) { data, status in
            let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard status == 200, let j, j["transaction"] != nil else {
                if status == 429 || status >= 500 { throw RPCRetry.Again(true, JupiterError(data, status)) }
                let said = (j?["cause"] as? String) ?? (j?["error"] as? String)
                throw said.map(JupiterError.init(message:)) ?? JupiterError(data, status)
            }
            return j
        }
    }
}

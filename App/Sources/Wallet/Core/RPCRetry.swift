import Foundation

/// Asking a public node again. A throttle (429), a server error, a dropped connection or a node's bad second
/// («header not found», «node is behind») gets four more tries, 1, 2, 4 and 8 s apart; any other answer is final —
/// a revert or a short balance says the same the second time.
public enum RPCRetry {
    /// What an answer's reader throws: `again` = worth asking once more.
    public struct Again: Error {
        public let again: Bool
        public let error: Error
        public init(_ again: Bool, _ error: Error) { self.again = again; self.error = error }
    }

    public static let delays: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8)]
    static let dropped: Set<URLError.Code> = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet,
                                             .dnsLookupFailed, .cannotFindHost]

    public static func run<T>(delays: [Duration] = delays, _ fetch: () async throws -> (Data, URLResponse),
                              answer: (Data, Int) throws -> T) async throws -> T {
        var attempt = 0
        while true {
            let failure: Error
            do {
                let (data, response) = try await fetch()
                do { return try answer(data, (response as? HTTPURLResponse)?.statusCode ?? 0) } catch let e as Again {
                    guard e.again else { throw e.error }
                    failure = e.error
                }
            } catch let e as URLError where dropped.contains(e.code) {
                failure = e
            }
            guard attempt < delays.count else { throw failure }
            try await networkPause(delays[attempt])
            attempt += 1
        }
    }

    /// What a service answered when it refused, as a line for the chat: its own words, never a gateway's error page —
    /// Jupiter's nginx «503 Service Temporarily Unavailable» once went into the chat as raw HTML. `status` 0: not known.
    public static func said(_ body: Data, status: Int = 0) -> String {
        let text = String(decoding: body.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty || text.hasPrefix("<") else { return text }
        return "no answer right now\(status > 0 ? " (HTTP \(status))" : ""). Try again in a minute."
    }

    /// A node's error message that a second ask may not get.
    public static func transient(_ message: String) -> Bool {
        let m = message.lowercased()
        guard !m.contains("revert") else { return false }
        return ["rate limit", "too many requests", "timeout", "timed out", "temporarily", "try again", "header not found",
                "node is behind", "service unavailable", "internal error", "overloaded",
                // A node's quota, not the request's fault: the retry goes to the next node.
                "usage limit", "quota"].contains { m.contains($0) }
    }
}

import Foundation

extension URLRequest {
    /// A JSON-RPC 2.0 POST of `method` with `params` to `url` (Solana's and EVM's nodes alike).
    public static func jsonRPC(_ url: URL, method: String, params: [Any], timeout: TimeInterval = 30) throws -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        return request
    }
}

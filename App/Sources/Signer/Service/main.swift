import Foundation
import SignerAPI
import XPCPeer

/// Signer: XPC service inside ihatecrypto.app. Sandboxed with no network entitlement, it holds the seed
/// in the data-protection Keychain under its own access group, checks every request with the guard and
/// only then signs. The app never sees the seed or a private key.
final class ServiceDelegate: NSObject, NSXPCListenerDelegate {
    static let app = XPCPeer.app(Bundle.main.bundleIdentifier, suffix: ".signer")

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Only the app this signer is built into, signed by the same team as the signer, may talk to it:
        // app.ihatecrypto.mac for app.ihatecrypto.mac.signer; the development copy's signer (….dev.signer) takes only
        // the development copy. A signer without a team (unsigned, ad hoc) takes nobody.
        guard XPCPeer.admitOnly(Self.app, connection) else { return false }
        connection.exportedInterface = NSXPCInterface(with: SignerXPC.self)
        connection.exportedObject = SignerService()
        connection.resume()
        return true
    }
}

final class SignerService: NSObject, SignerXPC {
    func handle(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        var answer: SignerReply
        do { answer = try Signer.handle(try JSONDecoder().decode(SignerRequest.self, from: request)) }
        catch let wait as CodeNeeded {
            // The app asks for the passcode, then sends the same request again (SignerClient.send).
            answer = SignerReply(ok: false, error: wait.reason)
            answer.needsCode = true
        }
        catch { answer = SignerReply(ok: false, error: error.localizedDescription) }
        reply((try? JSONEncoder().encode(answer)) ?? Data())
    }
}

SeedStore.watchPresence()
let delegate = ServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()

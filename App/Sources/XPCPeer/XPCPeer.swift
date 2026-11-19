import Foundation
import Security

/// Who may talk to one of the app's XPC services (the signer, the helper): only the app it's built into, signed by the
/// same Apple team as the service itself. A service without a team (unsigned, ad hoc) takes nobody.
public enum XPCPeer {
    /// The Apple team that signed this process, read from its own signature; nil when it's unsigned or signed ad hoc.
    public static let team: String? = {
        var me: SecCode?, onDisk: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// The app a service is built into, from the service's bundle id: app.ihatecrypto.mac for app.ihatecrypto.mac.signer,
    /// the development copy for ….dev.signer. `suffix`: «.signer», «.helper».
    public static func app(_ bundleID: String?, suffix: String) -> String {
        bundleID.flatMap { $0.hasSuffix(suffix) ? String($0.dropLast(suffix.count)) : nil } ?? "app.ihatecrypto.mac"
    }

    /// Holds `connection` to that app and team. False: this service has no team, and the connection is refused.
    public static func admitOnly(_ app: String, _ connection: NSXPCConnection) -> Bool {
        guard let team else { return false }
        connection.setCodeSigningRequirement("identifier \"\(app)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"")
        return true
    }
}

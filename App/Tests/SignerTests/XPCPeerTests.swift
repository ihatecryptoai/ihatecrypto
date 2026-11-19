import Testing
import XPCPeer

/// The signer and the helper each admit only the app they're built into: its id is theirs without the suffix.
@Test func aServiceAdmitsOnlyTheAppItIsBuiltInto() {
    #expect(XPCPeer.app("app.ihatecrypto.mac.signer", suffix: ".signer") == "app.ihatecrypto.mac")
    #expect(XPCPeer.app("app.ihatecrypto.mac.dev.signer", suffix: ".signer") == "app.ihatecrypto.mac.dev")
    #expect(XPCPeer.app("app.ihatecrypto.mac.dev.helper", suffix: ".helper") == "app.ihatecrypto.mac.dev")
    // Another suffix, or none: the release app, never something derived from a foreign id.
    #expect(XPCPeer.app("com.evil.signer.helper", suffix: ".signer") == "app.ihatecrypto.mac")
    #expect(XPCPeer.app(nil, suffix: ".helper") == "app.ihatecrypto.mac")
}

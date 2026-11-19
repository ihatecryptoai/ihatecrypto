import Foundation

/// A wait between two reads of a network or an exchange. A Debug build's test run makes it a fraction of the real one
/// (IHATECRYPTO_TEST_PAUSE, e.g. 0.02): the waits are for real exchanges, and a test's stub answers at once. Release
/// builds (the app, the Dev copy) never read it; a Debug build (swift run, run.sh, build-app.sh Debug) does, so don't
/// set it in a shell that runs one against real networks.
public func networkPause(_ wait: Duration) async throws { try await Task.sleep(for: wait * pauseScale) }
#if DEBUG
let pauseScale = Double(ProcessInfo.processInfo.environment["IHATECRYPTO_TEST_PAUSE"] ?? "").flatMap { (0...1).contains($0) ? $0 : nil } ?? 1
#else
let pauseScale = 1.0
#endif

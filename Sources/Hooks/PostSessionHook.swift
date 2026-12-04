import CallTapCore
import Foundation

/// Runs the user's post-session executable (§5.8).
///
/// Contract: no argv; working directory = the session folder; stdin = `session.json`;
/// env `CALLTAP_SESSION_DIR`, `CALLTAP_SESSION_ID`, `CALLTAP_EVENT=session.finished`;
/// 120 s timeout; never retried automatically.
public struct PostSessionHook: Sendable {
    public static let timeoutSeconds: TimeInterval = 120
    public static let stderrTailBytes = 4096
    public static let event = "session.finished"

    public let executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// The environment the hook gets, on top of the app's own.
    public static func environment(sessionDir: URL, sessionID: UUID) -> [String: String] {
        let p = CallTapIdentity.envPrefix
        return [
            p + "SESSION_DIR": sessionDir.path,
            p + "SESSION_ID": sessionID.uuidString,
            p + "EVENT": event,
        ]
    }

    public func run(sessionDir: URL, manifest: SessionManifest) async throws -> HookStatus {
        throw NotImplemented("PostSessionHook.run")
    }
}

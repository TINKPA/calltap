import CallTapCore
import Foundation

/// Runs the user's post-session executable (§5.8).
///
/// Contract: no argv; working directory = the session folder; stdin = `session.json`;
/// env `CALLTAP_SESSION_DIR`, `CALLTAP_SESSION_ID`, `CALLTAP_EVENT=session.finished`
/// merged over the app's own environment; 120 s timeout; never retried automatically.
///
/// On timeout the hook's whole process group gets SIGTERM, then SIGKILL after
/// a short grace period, so a script cannot leave work running behind it.
public struct PostSessionHook: Sendable {
    public static let timeoutSeconds: TimeInterval = 120
    public static let stderrTailBytes = 4096
    public static let event = "session.finished"
    /// `CALLTAP_EVENT` for a run started from Settings › Hook › Test, so a script can tell it apart.
    public static let testEvent = "test"
    /// Seconds between SIGTERM and SIGKILL after a timeout.
    static let killGraceSeconds: TimeInterval = 5

    public let executable: URL
    /// Seconds the hook may run; `timeoutSeconds` unless a caller needs otherwise.
    public let timeout: TimeInterval
    let killGrace: TimeInterval

    public init(executable: URL) {
        self.init(executable: executable, timeout: Self.timeoutSeconds)
    }

    public init(executable: URL, timeout: TimeInterval) {
        self.init(executable: executable, timeout: timeout, killGrace: Self.killGraceSeconds)
    }

    init(executable: URL, timeout: TimeInterval, killGrace: TimeInterval) {
        self.executable = executable
        self.timeout = timeout
        self.killGrace = killGrace
    }

    /// The environment the hook gets, on top of the app's own.
    public static func environment(sessionDir: URL, sessionID: UUID) -> [String: String] {
        environment(sessionDir: sessionDir, sessionID: sessionID, event: event)
    }

    /// Same as `environment(sessionDir:sessionID:)` with a different `CALLTAP_EVENT`.
    public static func environment(sessionDir: URL, sessionID: UUID, event: String) -> [String: String] {
        let p = CallTapIdentity.envPrefix
        return [
            p + "SESSION_DIR": sessionDir.path,
            p + "SESSION_ID": sessionID.uuidString,
            p + "EVENT": event,
        ]
    }

    /// Checks the chosen file can run: it exists, is a file, and is executable.
    /// Settings calls this when the user picks a script, so the problem shows up then
    /// and not after the next call.
    public func validate() throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: executable.path, isDirectory: &isDirectory) else {
            throw HookError.notFound(path: executable.path)
        }
        guard !isDirectory.boolValue else { throw HookError.isDirectory(path: executable.path) }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw HookError.notExecutable(path: executable.path)
        }
    }

    /// Runs the hook for a finished session. Throws `HookError` when it cannot be
    /// started; once started, every outcome (failure, timeout) is a `HookStatus`
    /// for the manifest.
    public func run(sessionDir: URL, manifest: SessionManifest) async throws -> HookStatus {
        let env = Self.environment(sessionDir: sessionDir, sessionID: manifest.id)
        return try await run(sessionDir: sessionDir, stdin: SessionManifest.encoder.encode(manifest), environment: env)
    }

    /// Runs the hook once against a throwaway sample session with
    /// `CALLTAP_EVENT=test`, for the Test button in Settings. The sample folder
    /// (in the temporary directory) has a `session.json`, `transcript.md` and
    /// `summary.md`, so a script's normal path can be tried end to end.
    public func testRun() async throws -> HookStatus {
        let sample = try HookTestSession.make()
        let env = Self.environment(sessionDir: sample.directory, sessionID: sample.manifest.id, event: Self.testEvent)
        return try await run(sessionDir: sample.directory, stdin: SessionManifest.encoder.encode(sample.manifest),
                             environment: env)
    }

    private func run(sessionDir: URL, stdin: Data, environment: [String: String]) async throws -> HookStatus {
        try validate()
        let ranAt = Date()
        let clock = ContinuousClock()
        let started = clock.now
        let process = HookProcess(
            executable: executable, workingDirectory: sessionDir,
            environment: ProcessInfo.processInfo.environment.merging(environment) { _, contract in contract },
            stdin: stdin, timeout: timeout, killGrace: killGrace, stderrLimit: Self.stderrTailBytes)
        Log.hooks.info("running hook \(executable.lastPathComponent, privacy: .public)")
        let outcome = try await process.run()
        let elapsed = clock.now - started
        let duration = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        Log.hooks.info("hook exited \(outcome.exitCode) after \(duration, format: .fixed(precision: 1)) s, timedOut \(outcome.timedOut)")
        return HookStatus(exitCode: outcome.exitCode, stderrTail: Self.decodeTail(outcome.stderrTail),
                          duration: duration, timedOut: outcome.timedOut, ranAt: ranAt)
    }

    /// Decodes the stderr tail as UTF-8, dropping a character the 4 KB cut split in half.
    static func decodeTail(_ data: Data) -> String {
        let start = data.firstIndex { $0 & 0xC0 != 0x80 } ?? data.endIndex
        return String(decoding: data[start...], as: UTF8.self)
    }
}

/// Why a hook could not be started.
public enum HookError: LocalizedError, Sendable, Equatable {
    case notFound(path: String)
    case isDirectory(path: String)
    case notExecutable(path: String)
    /// `posix_spawn` failed; `code` is the errno.
    case launchFailed(path: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path):
            String(localized: "The hook \(path) does not exist.", bundle: .module)
        case .isDirectory(let path):
            String(localized: "The hook \(path) is a folder, not a script or program.", bundle: .module)
        case .notExecutable(let path):
            String(localized: "The hook \(path) is not executable. Run chmod +x on it.", bundle: .module)
        case .launchFailed(let path, let code) where code == ENOEXEC:
            String(localized: "The hook \(path) could not be started. A script needs a first line such as #!/bin/sh.", bundle: .module)
        case .launchFailed(let path, let code):
            String(localized: "The hook \(path) could not be started: \(String(cString: strerror(code))).", bundle: .module)
        }
    }
}

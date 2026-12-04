import CallTapCore
import Foundation
import Hooks

/// What Settings › Hook tells the user about the hook contract (§5.8),
/// derived from `PostSessionHook` so it cannot drift from what runs.
enum PostSessionHookContract {
    static var environmentNames: [String] {
        PostSessionHook.environment(sessionDir: URL(fileURLWithPath: "/"), sessionID: UUID()).keys.sorted()
    }

    static var timeout: TimeInterval { PostSessionHook.timeoutSeconds }
}

/// "Test Run": runs the chosen hook against a sample session in a fresh
/// temporary folder, never against the user's library.
enum HookTester {
    static func run(executable: URL) async -> HookTestState {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("calltap-hook-test-\(UUID().uuidString)", isDirectory: true)
        var manifest = SessionManifest(app: "FaceTime", bundleID: "com.apple.FaceTime",
                                       startedAt: Date().addingTimeInterval(-600),
                                       detection: DetectionInfo(mode: .ask, trigger: "test"))
        manifest.endedAt = Date()
        manifest.userTitle = "CallTap hook test"
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try SessionManifest.encoder.encode(manifest).write(to: dir.appendingPathComponent("session.json"))
            let status = try await PostSessionHook(executable: executable).run(sessionDir: dir, manifest: manifest)
            return .finished(status)
        } catch {
            return .failed(L("Could not run the script: \(String(describing: error))"))
        }
    }
}

import CallTapCore
import Foundation

/// The sample session `PostSessionHook.testRun()` hands to a hook: a folder
/// shaped like a real one (§5.5) with made-up content and no audio.
///
/// It lives at one fixed place in the temporary directory and is rewritten on
/// every test, so repeated tests do not pile up folders.
enum HookTestSession {
    static let folderName = "calltap-hook-test"
    static let sessionFolder = "2026-01-01 0900 Test Call"

    static let transcript = """
        ## 09:00 · Test Call · 1 min
        **Them** [00:00:02] Hi, this is a test call from calltap.
        **Me** [00:00:05] Great, I'll send the notes afterwards.

        """

    static let summary = """
        # Test call from calltap

        ## Key points

        - This is sample data from Settings › Hook › Test.

        ## Action items

        - [ ] Me: send the notes

        """

    static func make() throws -> (directory: URL, manifest: SessionManifest) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: folderName, directoryHint: .isDirectory)
            .appending(path: sessionFolder, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let start = Date(timeIntervalSince1970: 1_767_258_000) // 2026-01-01 09:00 UTC
        var manifest = SessionManifest(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001") ?? UUID(),
                                       app: "Test Call", bundleID: CallTapIdentity.appBundleID,
                                       startedAt: start, detection: DetectionInfo(mode: .manual, trigger: "manual"))
        manifest.endedAt = start.addingTimeInterval(60)
        manifest.transcript = .done(file: "transcript.md", engine: "sample", locale: "en-US")
        manifest.summary = .done(file: "summary.md", engine: "sample", locale: "en-US")
        manifest.tags = ["test"]

        try SessionManifest.encoder.encode(manifest).write(to: directory.appending(path: "session.json"), options: .atomic)
        try Data(transcript.utf8).write(to: directory.appending(path: "transcript.md"), options: .atomic)
        try Data(summary.utf8).write(to: directory.appending(path: "summary.md"), options: .atomic)
        return (directory, manifest)
    }
}

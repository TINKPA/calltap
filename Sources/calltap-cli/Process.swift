import CallTapCore
import Foundation
import Library
import Recording

/// `calltap process <session-dir>`: runs the app's post-processing pipeline
/// (compress → transcribe → merge → summarize → hook) over one session
/// folder now, printing each step, then the manifest's outcome. The session
/// is taken as closed, so its CAFs are compressed without the 2-minute wait.
func process(sessionDir: String, options: ProcessingOptions) async throws {
    let folder = URL(fileURLWithPath: (sessionDir as NSString).expandingTildeInPath, isDirectory: true)
        .standardizedFileURL
    let manifestURL = folder.appendingPathComponent(SessionStore.manifestName)
    let manifest: SessionManifest
    do {
        manifest = try SessionManifest.decoder.decode(SessionManifest.self, from: Data(contentsOf: manifestURL))
    } catch {
        throw CLIError("not a session folder (no readable \(SessionStore.manifestName)): \(folder.path)")
    }
    guard manifest.endedAt != nil else {
        throw CLIError("the session in \(folder.lastPathComponent) has not ended (still recording, or cut off: "
                       + "the app closes such sessions at launch)")
    }

    let store = SessionStore(root: folder.deletingLastPathComponent())
    // The library finds sessions by id; a Finder copy shares its original's id
    // and the library keeps only the first by name. Never work on the other one.
    let resolved = try await store.folder(for: manifest.id).url.standardizedFileURL
    guard resolved.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath() else {
        throw CLIError("\(folder.lastPathComponent) has the same session id as \(resolved.lastPathComponent), "
                       + "which the library uses instead; process that folder, or give the copy a new \"id\"")
    }
    let stateFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(CallTapIdentity.name)-process-\(UUID().uuidString).json")
    let queue = PostProcessingQueue(store: store, stateFile: stateFile, settleSeconds: 0, options: { options })
    let id = manifest.id
    let printer = Task {
        var lastStep: PostProcessingQueue.Step?
        for await update in queue.updates where update.sessionID == id {
            if let error = update.error {
                print("  \(update.step?.rawValue ?? "queue"): \(error)")
            } else if let step = update.step, step != lastStep {
                lastStep = step
                print("\(step.rawValue)…")
            }
        }
    }
    let started = Date()
    await queue.enqueue(id)
    await queue.waitUntilIdle()
    printer.cancel()
    try? FileManager.default.removeItem(at: stateFile)   // our own scratch state, not user data

    let done = try await store.manifest(for: id)
    print(String(format: "done in %.1f s", Date().timeIntervalSince(started)))
    for track in done.tracks {
        var line = "  \(track.name.rawValue): \(track.file), \(clockString(track.duration)), \(track.codec.rawValue)"
        if let device = track.inputDevice { line += ", \(device)" }
        if let error = track.compressionError { line += ", not compressed: \(error)" }
        print(line)
    }
    print("  transcript: \(describe(done.transcript))")
    print("  summary:    \(describe(done.summary))")
    if let hook = done.hook {
        let outcome = hook.timedOut ? "timed out" : hook.exitCode.map { "exit \($0)" } ?? "did not start"
        print(String(format: "  hook:       %@ after %.1f s", outcome, hook.duration)
              + (hook.stderrTail.isEmpty ? "" : "; stderr: \(hook.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines))"))
    } else {
        print("  hook:       none set")
    }
    if let title = done.userTitle { print("  title:      \(title)") }
}

private func describe(_ status: ArtifactStatus) -> String {
    switch status {
    case .pending: "pending"
    case .done(let file, let engine, let locale): "\(file) (\(engine)\(locale.map { ", \($0)" } ?? ""))"
    case .failed(let message): "failed: \(message)"
    case .unavailable(let reason): "unavailable: \(reason)"
    }
}

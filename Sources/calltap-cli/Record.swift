import AudioCapture
import AVFoundation
import CallTapCore
import Detection
import Foundation
import Library
import Recording

/// Where `record` writes and when it stops.
struct RecordOptions {
    /// A plain folder for the two CAFs.
    var out: String?
    /// A library root: the recording becomes a session (folder + `session.json`)
    /// that `calltap process` and the app can work on.
    var library: String?
    /// Stop after this many seconds instead of waiting for Ctrl-C.
    var seconds: Double?
    /// Record the other side only (no microphone, so no microphone prompt).
    var microphone = true
}

/// `calltap record <app|pid>`: both tracks until Ctrl-C (or `--seconds`),
/// printing `LEVEL remote=<dBFS> mic=<dBFS>` once a second like the prototype.
@MainActor
func record(query: String, options: RecordOptions) async throws {
    let catalog = try AppCatalog.bundled()
    let match = ProcessMatch(query: query, catalog: catalog)
    let processes = match.select(try AudioProcessMonitor.currentProcesses())
    guard !processes.isEmpty else {
        throw CLIError("no audio process matches \"\(query)\". Run `calltap list` to see names and PIDs.")
    }

    let destination = try await Destination(options, match: match, processes: processes)
    print("recording → \(destination.folder.path)")
    for p in processes {
        print("  tap \(p.pid) \(p.bundleID) \(p.name)\(p.isOutputting ? " [out]" : "")\(p.isUsingMic ? " [mic]" : "")")
    }

    if options.microphone, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }
    let t0 = HostTime.now
    let targets = TapTargets(objectIDs: processes.map(\.objectID),
                             bundleIDs: match.entry?.tapRule == .bundle ? match.entry?.bundleIDs ?? [] : [],
                             resolve: {
                                 let found = (try? AudioProcessMonitor.currentProcesses()).map(match.select) ?? []
                                 return found.map(\.objectID)
                             })
    let remote = try TrackRecorder.remote(targets: targets, url: destination.folder.appendingPathComponent("remote.caf"),
                                          t0: t0)
    var mic: TrackRecorder?
    if options.microphone {
        do {
            mic = try TrackRecorder.microphone(url: destination.folder.appendingPathComponent("mic.caf"), t0: t0)
        } catch {
            print("  microphone not recorded (\(error.localizedDescription)); recording the other side only")
        }
    }
    try await destination.named(mic: mic != nil)

    let meter = LevelMeter()
    let tasks = meter.watch(remote: remote, mic: mic)
    print(options.seconds.map { String(format: "recording for %.0f s; Ctrl-C stops early", $0) } ?? "recording; Ctrl-C to stop")
    let started = Date()
    await waitForStop(after: options.seconds)
    tasks.forEach { $0.cancel() }

    let stopAt = HostTime.now
    let remoteStats = remote.stop(at: stopAt)
    let micStats = mic?.stop(at: stopAt)
    print("stopped after \(clockString(remoteStats.duration))")
    report("remote", remoteStats)
    if let micStats { report("mic", micStats) }
    try await destination.finish(remote: remoteStats, mic: micStats, length: Date().timeIntervalSince(started))
    print(destination.session == nil ? "files in \(destination.folder.path)" : "session in \(destination.folder.path)")
}

/// A plain output folder, or a new session in a library.
@MainActor
private struct Destination {
    let folder: URL
    let store: SessionStore?
    let session: UUID?

    init(_ options: RecordOptions, match: ProcessMatch, processes: [AudioProcessInfo]) async throws {
        guard let library = options.library else {
            folder = try outputFolder(options.out, label: match.label)
            store = nil
            session = nil
            return
        }
        let root = URL(fileURLWithPath: (library as NSString).expandingTildeInPath, isDirectory: true)
        let store = SessionStore(root: root)
        let main = processes.first { $0.pid == match.pid } ?? processes[0]
        let app = match.entry?.name ?? [main.name, main.bundleID].first { !$0.isEmpty } ?? "pid \(main.pid)"
        let bundleID = match.entry?.bundleIDs.first ?? main.bundleID
        do {
            let created = try await store.create(app: app, bundleID: bundleID,
                                                 detection: DetectionInfo(mode: .manual, trigger: "cli"))
            folder = created.url
            session = created.id
        } catch {
            throw CLIError("cannot create a session in \(root.path): \(error.localizedDescription)")
        }
        self.store = store
    }

    /// Names the track files in the manifest at once, as the app does, so a crash leaves a usable session.
    func named(mic: Bool) async throws {
        guard let store, let session else { return }
        let tracks = [TrackEntry(name: .remote, file: "remote.caf")] + (mic ? [TrackEntry(name: .mic, file: "mic.caf")] : [])
        try await store.update(session) { $0.tracks = tracks }
    }

    func finish(remote: TrackStats, mic: TrackStats?, length: Double) async throws {
        guard let store, let session else { return }
        let tracks = [TrackEntry(remote, name: .remote, file: "remote.caf", fallbackDuration: length)]
            + (mic.map { [TrackEntry($0, name: .mic, file: "mic.caf", fallbackDuration: length)] } ?? [])
        let endedAt = Date()
        try await store.update(session) { m in
            m.endedAt = endedAt
            m.tracks = tracks
            m.detection.stopReason = "user"
        }
    }

}

/// Which processes `record` taps: a PID (plus its children), a catalog app
/// by id or name (its tap rule), or any process whose bundle ID or name contains the query.
private struct ProcessMatch: Sendable {
    let query: String
    let pid: pid_t?
    let entry: AppCatalog.Entry?

    init(query: String, catalog: AppCatalog) {
        self.query = query.lowercased()
        pid = pid_t(query)
        entry = pid == nil
            ? catalog.apps.first { $0.id.lowercased() == query.lowercased() || $0.name.lowercased() == query.lowercased() }
            : nil
    }

    var label: String { entry?.id ?? query }

    func select(_ processes: [AudioProcessInfo]) -> [AudioProcessInfo] {
        if let pid {
            return processes.filter { $0.pid == pid || $0.parentPID == pid }
        }
        if let entry {
            return TapTargetResolver.members(of: entry, in: processes)
        }
        return processes.filter { $0.bundleID.lowercased().contains(query) || $0.name.lowercased().contains(query) }
    }
}

private func outputFolder(_ out: String?, label: String) throws -> URL {
    let url: URL
    if let out {
        url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true)
    } else {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let safe = label.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "-")
        url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("calltap-\(safe)-\(f.string(from: Date()))", isDirectory: true)
    }
    do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
        throw CLIError("cannot create \(url.path): \(error.localizedDescription)")
    }
    return url
}

/// Latest peak per track; prints a LEVEL line every second and health events as they come.
@MainActor
private final class LevelMeter {
    private var remoteDB = -120.0
    private var micDB = -120.0

    func watch(remote: TrackRecorder, mic: TrackRecorder?) -> [Task<Void, Never>] {
        var tasks = [
            Task { for await db in remote.levels { self.remoteDB = db } },
            Task { for await h in remote.health { Self.show(h, track: "remote") } },
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    print(String(format: "LEVEL remote=%.1f mic=%.1f", self.remoteDB, self.micDB))
                }
            },
        ]
        if let mic {
            tasks.append(Task { for await db in mic.levels { self.micDB = db } })
            tasks.append(Task { for await h in mic.health { Self.show(h, track: "mic") } })
        }
        return tasks
    }

    private static func show(_ health: TrackHealth, track: String) {
        switch health {
        case .ok: break
        case .rebuilt(let reason): print("  \(track) track rebuilt (\(reason.rawValue))")
        case .suspectNoPermission:
            print("  \(track) track is digital silence while the app plays audio: "
                        + "check System Settings › Privacy & Security › Screen & System Audio Recording")
        }
    }
}

private func report(_ name: String, _ s: TrackStats) {
    var line = "  \(name): \(clockString(s.duration)), peak \(String(format: "%.1f", s.peakDB)) dBFS"
    if s.filledSilenceSeconds >= 1 { line += String(format: ", %.0f s of silence filled", s.filledSilenceSeconds) }
    if s.rebuilds > 0 { line += ", \(s.rebuilds) rebuilds (\(s.rebuildReasons.map(\.rawValue).joined(separator: ", ")))" }
    print(line)
}

/// Suspends until Ctrl-C or SIGTERM, or until `seconds` have passed.
private func waitForStop(after seconds: Double?) async {
    let (stops, continuation) = AsyncStream<Void>.makeStream()
    let sources = [SIGINT, SIGTERM].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler { continuation.yield() }
        source.resume()
        return source
    }
    let timer = seconds.map { seconds in
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            continuation.yield()
        }
    }
    for await _ in stops { break }
    timer?.cancel()
    sources.forEach { $0.cancel() }
}

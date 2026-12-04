import AudioCapture
import AVFoundation
import CallTapCore
import Detection
import Foundation
import Recording

/// `calltap record <app|pid>`: both tracks into a new folder until Ctrl-C,
/// printing `LEVEL remote=<dBFS> mic=<dBFS>` once a second like the prototype.
@MainActor
func record(query: String, out: String?) async throws {
    let monitor = AudioProcessMonitor()
    let catalog = try AppCatalog.bundled()
    let match = ProcessMatch(query: query, catalog: catalog)
    let processes = match.select(try monitor.snapshotNow().processes)
    guard !processes.isEmpty else {
        throw CLIError("no audio process matches \"\(query)\". Run `calltap list` to see names and PIDs.")
    }

    let folder = try outputFolder(out, label: match.label)
    print("recording → \(folder.path)")
    for p in processes {
        print("  tap \(p.pid) \(p.bundleID) \(p.name)\(p.isOutputting ? " [out]" : "")\(p.isUsingMic ? " [mic]" : "")")
    }

    if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }
    let t0 = HostTime.now
    let targets = TapTargets(objectIDs: processes.map(\.objectID),
                             bundleIDs: match.entry?.tapRule == .bundle ? match.entry?.bundleIDs ?? [] : [],
                             resolve: {
                                 let found = (try? monitor.snapshotNow()).map { match.select($0.processes) } ?? []
                                 return found.map(\.objectID)
                             })
    let remote = try TrackRecorder.remote(targets: targets, url: folder.appendingPathComponent("remote.caf"), t0: t0)
    let mic: TrackRecorder?
    do {
        mic = try TrackRecorder.microphone(url: folder.appendingPathComponent("mic.caf"), t0: t0)
    } catch {
        mic = nil
        print("  microphone not recorded (\(error.localizedDescription)); recording the other side only")
    }

    let meter = LevelMeter()
    let tasks = meter.watch(remote: remote, mic: mic)
    print("recording; Ctrl-C to stop")
    await waitForInterrupt()
    tasks.forEach { $0.cancel() }

    let stopAt = HostTime.now
    let remoteStats = remote.stop(at: stopAt)
    let micStats = mic?.stop(at: stopAt)
    print("stopped after \(clockString(remoteStats.duration))")
    report("remote", remoteStats)
    if let micStats { report("mic", micStats) }
    print("files in \(folder.path)")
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

/// Suspends until the first Ctrl-C.
private func waitForInterrupt() async {
    signal(SIGINT, SIG_IGN)
    let (interrupts, continuation) = AsyncStream<Void>.makeStream()
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    source.setEventHandler { continuation.yield() }
    source.resume()
    for await _ in interrupts { break }
    source.cancel()
}

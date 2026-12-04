#if DEBUG
import AudioCapture
import AVFoundation
import CallTapCore
import Detection
import Foundation
import Library
import os

// DEBUG builds only (release builds do not contain this file's code): a
// pretend call for UI tests of the prompt panel and the menu's Ask / Auto /
// Manual states. The real detector and pipeline run; only the process list
// and the two recorders are scripted, so no audio is tapped, no permission is
// needed and no system prompt can appear. See App/UITEST.md.

extension SessionController {
    /// `--simulate-call <bundle ID> [seconds] [delay]`: the app appears to be
    /// in a call (microphone and output running) from `delay` seconds after
    /// launch for `seconds`, then leaves. Recordings are a quiet tone.
    public struct Simulation: Sendable, Equatable {
        public var bundleID: String
        public var seconds: Double
        public var delay: Double

        public init?(arguments: [String]) {
            guard let i = arguments.firstIndex(of: "--simulate-call"), i + 1 < arguments.count else { return nil }
            bundleID = arguments[i + 1]
            seconds = i + 2 < arguments.count ? Double(arguments[i + 2]) ?? 60 : 60
            delay = i + 3 < arguments.count ? Double(arguments[i + 3]) ?? 2 : 2
        }
    }

    /// `live()` with the scripted source and tone recorders.
    public static func simulated(_ simulation: Simulation) -> SessionController {
        let settings = SettingsStore()
        let store = SessionStore(root: settings.value.libraryURL)
        let queue = PostProcessingQueue(store: store, stateFile: applicationSupportDirectory()
            .appendingPathComponent("queue.json"),
            options: { await MainActor.run { ProcessingOptions(settings.value) } })
        let catalog = (try? AppCatalog.bundled()) ?? .empty
        let controller = SessionController(
            settings: settings, store: store, catalog: catalog, source: SimulatedCallSource(simulation),
            recorders: ToneRecorders(), queue: queue, clock: SystemClock(), hostTime: { HostTime.now },
            makeDetector: { CallDetector(catalog: $0, tuning: $1) })
        Log.session.info("simulating a call of \(simulation.bundleID, privacy: .public) for \(simulation.seconds)s")
        Task { await queue.resume() }
        return controller
    }
}

/// Reports one pretend call process every half second.
final class SimulatedCallSource: SnapshotSource, @unchecked Sendable {
    let snapshots: AsyncStream<AudioSnapshot>
    private let continuation: AsyncStream<AudioSnapshot>.Continuation
    private let simulation: SessionController.Simulation
    private let lock = OSAllocatedUnfairLock<Config>(initialState: Config())
    private let launched = ProcessInfo.processInfo.systemUptime
    private var task: Task<Void, Never>?

    private struct Config {
        var catalog = AppCatalog.empty
        var hintSources = BrowserHintSources()
        var onAutomationConsentNeeded: (@Sendable (String) -> Void)?
    }

    init(_ simulation: SessionController.Simulation) {
        self.simulation = simulation
        (snapshots, continuation) = AsyncStream.makeStream()
    }

    var catalog: AppCatalog {
        get { lock.withLock { $0.catalog } }
        set { lock.withLock { $0.catalog = newValue } }
    }
    var hintSources: BrowserHintSources {
        get { lock.withLock { $0.hintSources } }
        set { lock.withLock { $0.hintSources = newValue } }
    }
    var onAutomationConsentNeeded: (@Sendable (String) -> Void)? {
        get { lock.withLock { $0.onAutomationConsentNeeded } }
        set { lock.withLock { $0.onAutomationConsentNeeded = newValue } }
    }

    func start() throws {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.continuation.yield(self.snapshot())
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    func snapshotNow() throws -> AudioSnapshot { snapshot() }
    func processesNow() throws -> [AudioProcessInfo] { snapshot().processes }

    private func snapshot() -> AudioSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - launched
        let inCall = elapsed >= simulation.delay && elapsed < simulation.delay + simulation.seconds
        let process = AudioProcessInfo(objectID: 90_001, pid: 90_001, parentPID: 1, bundleID: simulation.bundleID,
                                       name: "", isUsingMic: inCall, isOutputting: inCall)
        return AudioSnapshot(time: now, processes: elapsed >= simulation.delay ? [process] : [])
    }
}

/// Writes a quiet 440 Hz tone (remote) or 660 Hz (mic) as long as the
/// recording ran, and reports levels so the meters move.
struct ToneRecorders: TrackRecorderMaking {
    func makeRemote(targets: TapTargets, url: URL, t0: UInt64) throws -> any TrackRecording {
        ToneTrack(url: url, t0: t0, frequency: 440)
    }
    func makeMicrophone(url: URL, t0: UInt64) throws -> any TrackRecording {
        ToneTrack(url: url, t0: t0, frequency: 660)
    }
}

final class ToneTrack: TrackRecording, @unchecked Sendable {
    let levels: AsyncStream<Double>
    let health: AsyncStream<TrackHealth>
    private let levelContinuation: AsyncStream<Double>.Continuation
    private let healthContinuation: AsyncStream<TrackHealth>.Continuation
    private let url: URL
    private let t0: UInt64
    private let frequency: Double
    private var ticker: Task<Void, Never>?

    init(url: URL, t0: UInt64, frequency: Double) {
        self.url = url
        self.t0 = t0
        self.frequency = frequency
        (levels, levelContinuation) = AsyncStream.makeStream()
        (health, healthContinuation) = AsyncStream.makeStream()
        let continuation = levelContinuation
        ticker = Task {
            var phase = 0.0
            while !Task.isCancelled {
                phase += 0.7
                continuation.yield(-30 + 12 * sin(phase))
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    func stop(at hostTime: UInt64) -> TrackStats {
        ticker?.cancel()
        levelContinuation.finish()
        healthContinuation.finish()
        let seconds = max(0.5, HostTime.seconds(from: t0, to: hostTime))
        let rate = 48_000.0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let frames = AVAudioFrameCount(seconds * rate)
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
           let file = try? AVAudioFile(forWriting: url, settings: format.settings) {
            buffer.frameLength = frames
            let samples = buffer.floatChannelData![0]
            for i in 0..<Int(frames) { samples[i] = Float(0.05 * sin(2 * .pi * frequency * Double(i) / rate)) }
            try? file.write(from: buffer)
        }
        return TrackStats(duration: seconds, peakDB: -26)
    }
}
#endif

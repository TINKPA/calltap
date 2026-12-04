import AudioCapture
import CallTapCore
import Detection
import Foundation
import Library
import os
@testable import Recording
import Summary
import Transcription

/// A value shared between the test and code running off the main actor.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Value>
    init(_ value: Value) { lock = OSAllocatedUnfairLock(initialState: value) }
    var value: Value {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
    func mutate(_ change: @Sendable (inout Value) -> Void) { lock.withLock { change(&$0) } }
    func withLock<R: Sendable>(_ body: @Sendable (inout Value) -> R) -> R { lock.withLock { body(&$0) } }
}

func scratchDirectory(_ name: String = "calltap-rec") -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Controller fakes

final class FakeSource: SnapshotSource {
    let snapshots: AsyncStream<AudioSnapshot>
    let current = Locked(AudioSnapshot(time: 0, processes: []))
    let startError = Locked<String?>(nil)
    private let config = Locked(Config())

    struct Config: Sendable {
        var catalog = AppCatalog(apps: [], infra: [])
        var hintSources = BrowserHintSources()
        var onAutomationConsentNeeded: (@Sendable (String) -> Void)?
    }

    init() { snapshots = AsyncStream { _ in } }
    func start() throws {
        if let message = startError.value { throw FakeError(message) }
    }
    func snapshotNow() throws -> AudioSnapshot { current.value }
    func processesNow() throws -> [AudioProcessInfo] { current.value.processes }

    var catalog: AppCatalog {
        get { config.value.catalog }
        set { config.mutate { $0.catalog = newValue } }
    }
    var hintSources: BrowserHintSources {
        get { config.value.hintSources }
        set { config.mutate { $0.hintSources = newValue } }
    }
    var onAutomationConsentNeeded: (@Sendable (String) -> Void)? {
        get { config.value.onAutomationConsentNeeded }
        set { config.mutate { $0.onAutomationConsentNeeded = newValue } }
    }
}

struct FakeError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

final class FakeTrack: TrackRecording {
    let levels: AsyncStream<Double>
    let health: AsyncStream<TrackHealth>
    let url: URL
    let t0: UInt64
    let targets: TapTargets?
    let stoppedAt = Locked<UInt64?>(nil)
    /// What `stop` reports.
    let stats = Locked(TrackStats(duration: 0, filledSilenceSeconds: 1.5, rebuilds: 1, rebuildReasons: [.manual],
                                  peakDB: -12))
    private let levelContinuation: AsyncStream<Double>.Continuation
    private let healthContinuation: AsyncStream<TrackHealth>.Continuation

    init(url: URL, t0: UInt64, targets: TapTargets?) {
        self.url = url
        self.t0 = t0
        self.targets = targets
        (levels, levelContinuation) = AsyncStream.makeStream()
        (health, healthContinuation) = AsyncStream.makeStream()
    }

    func stop(at hostTime: UInt64) -> TrackStats {
        stoppedAt.value = hostTime
        levelContinuation.finish()
        healthContinuation.finish()
        return stats.value
    }
}

final class FakeRecorders: TrackRecorderMaking {
    let remotes = Locked<[FakeTrack]>([])
    let mics = Locked<[FakeTrack]>([])
    let failRemote = Locked(false)
    let failMic = Locked(false)

    func makeRemote(targets: TapTargets, url: URL, t0: UInt64) throws -> any TrackRecording {
        if failRemote.value { throw FakeError("tap refused") }
        let track = FakeTrack(url: url, t0: t0, targets: targets)
        remotes.mutate { $0.append(track) }
        return track
    }

    func makeMicrophone(url: URL, t0: UInt64) throws -> any TrackRecording {
        if failMic.value { throw FakeError("no input device") }
        let track = FakeTrack(url: url, t0: t0, targets: nil)
        mics.mutate { $0.append(track) }
        return track
    }
}

/// Hands the controller scripted detector actions and records what it was told.
final class DetectorScript: Sendable {
    let next = Locked<[DetectorAction]>([])
    let recordingStates = Locked<[RecordingState?]>([])
    let levels = Locked<[Double]>([])
    let builtWith = Locked<[AppCatalog]>([])

    var factory: DetectorFactory {
        { catalog, _ in
            self.builtWith.mutate { $0.append(catalog) }
            return ScriptedDetector(script: self)
        }
    }
}

struct ScriptedDetector: CallDetecting {
    let script: DetectorScript
    mutating func step(_ snapshot: AudioSnapshot, recording: RecordingState?) -> [DetectorAction] {
        script.recordingStates.mutate { $0.append(recording) }
        let actions = script.next.value
        script.next.value = []
        return actions
    }
    mutating func observeLevels(remoteDB: Double, micDB: Double, health: TrackHealth, at time: TimeInterval) {
        script.levels.mutate { $0.append(remoteDB) }
    }
}

// MARK: - Queue fakes

/// Ordered record of the work the queue did, e.g. "compress <folder name>".
final class WorkLog: Sendable {
    let entries = Locked<[String]>([])
    func add(_ s: String) { entries.mutate { $0.append(s) } }
}

struct FakeTranscriber: Transcriber {
    static let id = "fake.transcriber"
    let log: WorkLog
    var availability: Availability = .ready

    func availability(locale: Locale) async -> Availability { availability }
    func prepare(locale: Locale) async throws {}
    func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, any Error> {
        let session = audio.deletingLastPathComponent().lastPathComponent
        log.add("transcribe-\(audio.deletingPathExtension().lastPathComponent) \(session)")
        let isRemote = audio.lastPathComponent.hasPrefix("remote")
        return AsyncThrowingStream { c in
            if isRemote {
                c.yield(Segment(start: 1, end: 3, text: " Hello there "))
                c.yield(Segment(start: 9, end: 11, text: "How was the trip?"))
            } else {
                c.yield(Segment(start: 4, end: 6, text: "Hi!"))
            }
            c.finish()
        }
    }
}

struct FakeSummarizer: Summarizer {
    let log: WorkLog
    let title: Locked<String>
    var availability: Availability = .ready
    func availability() async -> Availability { availability }
    func summarize(_ transcript: Transcript, locale: Locale) async throws -> SessionSummary {
        log.add("summarize")
        return SessionSummary(title: title.value, bullets: ["\(transcript.lines.count) lines"], actionItems: ["Call back"])
    }
}

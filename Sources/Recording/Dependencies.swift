import AudioCapture
import CallTapCore
import Detection
import Foundation

// Seams between `SessionController` and the live system. The app uses the real
// types below; tests drive the controller with scripted fakes, so every flow
// (Ask / Auto / Manual, stop, discard, too short, back-to-back) runs without
// Core Audio or a real call.

/// Produces `AudioSnapshot`s: `AudioProcessMonitor` in the app.
protocol SnapshotSource: AnyObject, Sendable {
    var snapshots: AsyncStream<AudioSnapshot> { get }
    func start() throws
    func snapshotNow() throws -> AudioSnapshot
    /// The audio processes right now, without browser hints: cheap enough
    /// for a remote track's rebuild to re-resolve its targets.
    func processesNow() throws -> [AudioProcessInfo]
    /// The catalog browser hints are read for (the merged one Settings builds).
    var catalog: AppCatalog { get set }
    /// Settings › Browsers.
    var hintSources: BrowserHintSources { get set }
    /// Called once per browser when Apple Events hints need the user's consent.
    var onAutomationConsentNeeded: (@Sendable (String) -> Void)? { get set }
}

extension AudioProcessMonitor: SnapshotSource {
    func processesNow() throws -> [AudioProcessInfo] { try Self.currentProcesses() }
}

/// One recording track: `TrackRecorder` in the app.
protocol TrackRecording: AnyObject, Sendable {
    var levels: AsyncStream<Double> { get }
    var health: AsyncStream<TrackHealth> { get }
    func stop(at hostTime: UInt64) -> TrackStats
}

extension TrackRecorder: TrackRecording {}

/// Opens the two tracks of a session.
protocol TrackRecorderMaking: Sendable {
    func makeRemote(targets: TapTargets, url: URL, t0: UInt64) throws -> any TrackRecording
    func makeMicrophone(url: URL, t0: UInt64) throws -> any TrackRecording
}

struct LiveTrackRecorders: TrackRecorderMaking {
    func makeRemote(targets: TapTargets, url: URL, t0: UInt64) throws -> any TrackRecording {
        try TrackRecorder.remote(targets: targets, url: url, t0: t0)
    }
    func makeMicrophone(url: URL, t0: UInt64) throws -> any TrackRecording {
        try TrackRecorder.microphone(url: url, t0: t0)
    }
}

/// The detection rules: `CallDetector` in the app.
protocol CallDetecting: Sendable {
    mutating func step(_ snapshot: AudioSnapshot, recording: RecordingState?) -> [DetectorAction]
    mutating func observeLevels(remoteDB: Double, micDB: Double, health: TrackHealth, at time: TimeInterval)
}

extension CallDetector: CallDetecting {}

/// Builds a detector for a catalog and tuning; called again whenever Settings change them.
typealias DetectorFactory = @Sendable (AppCatalog, DetectorTuning) -> any CallDetecting

import CallTapCore
import Foundation

public enum StopReason: String, Sendable, Codable {
    /// Neither output nor mic for `idleLimit` seconds (§6.1 rule 5).
    case callEnded
    /// Screen Sharing guard: remote had sound, then silent for `remoteGoneSeconds`.
    case remoteSilentLong
    case tooShort
    /// The same app began a new call; this one closes and a new one starts.
    case newCallStarted
    case user
}

public enum DiscardReason: String, Sendable, Codable {
    /// Screen Sharing guard: remote silent for the first `noRemoteSeconds`.
    case falsePositiveScreenSharing
    case userSkipped
    case tooShort
}

public enum DetectorAction: Sendable, Equatable {
    case startRecording(target: CallTarget, trigger: String)
    case stopRecording(reason: StopReason)
    case discardRecording(reason: DiscardReason)
    case suppress(bundleID: String)
    case unsuppress(bundleID: String)
    /// Rule 7: show the one-time System Audio Recording alert.
    case warnNoPermission
}

/// What detection needs to know about the session in progress, if any.
public struct RecordingState: Sendable, Equatable {
    public var target: CallTarget
    public var startedAt: TimeInterval
    public var remoteEverHadSound: Bool
    public var lastRemoteSoundAt: TimeInterval?
    public var suspectNoPermission: Bool

    public init(target: CallTarget, startedAt: TimeInterval, remoteEverHadSound: Bool = false,
                lastRemoteSoundAt: TimeInterval? = nil, suspectNoPermission: Bool = false) {
        self.target = target
        self.startedAt = startedAt
        self.remoteEverHadSound = remoteEverHadSound
        self.lastRemoteSoundAt = lastRemoteSoundAt
        self.suspectNoPermission = suspectNoPermission
    }
}

/// Every detection threshold (§6.1: "thresholds live in DetectorTuning, not in code").
/// Defaults are the prototype's values, which came from real incidents.
public struct DetectorTuning: Sendable, Codable, Equatable {
    /// Start conditions must hold this long.
    public var startConfirm: TimeInterval = 1.5
    /// Browser base rule (mic + output, no meeting hint) must hold this long.
    public var browserStartConfirm: TimeInterval = 3
    /// Stop after this long with neither output nor mic.
    public var idleLimit: TimeInterval = 6
    /// Remote peak above this counts as sound (digital silence reads -120).
    public var soundDB: Double = -80
    /// Screen Sharing guard: no remote sound for this long from the start → discard.
    public var noRemoteSeconds: TimeInterval = 90
    /// Screen Sharing guard: had sound, then silent this long → stop and keep.
    public var remoteGoneSeconds: TimeInterval = 600
    /// Sessions shorter than this go to the Trash.
    public var minKeepSeconds: TimeInterval = 20

    public init() {}
    public static let `default` = DetectorTuning()
}

/// Pure detection logic: no I/O, no clocks. Fed one `AudioSnapshot` at a time (§5.3).
/// Phase 2 implements §6.1 rules 1–7 and §6.2 against the fixtures in Tests/DetectionTests.
public struct CallDetector: Sendable {
    public let catalog: AppCatalog
    public let tuning: DetectorTuning

    public init(catalog: AppCatalog, tuning: DetectorTuning = .default) {
        self.catalog = catalog
        self.tuning = tuning
    }

    public mutating func step(_ snapshot: AudioSnapshot, recording: RecordingState?) -> [DetectorAction] {
        []
    }

    public mutating func observeLevels(remoteDB: Double, micDB: Double, health: TrackHealth, at time: TimeInterval) {}
}

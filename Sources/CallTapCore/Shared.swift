import CoreAudio
import Foundation

/// Health of one track, reported by `AudioCapture` and read by detection (§5.2, §6.1 rule 7).
public enum TrackHealth: Sendable, Hashable, Codable {
    case ok
    case rebuilt(reason: RebuildReason)
    /// Exact zeros for 60 s while the target was outputting and a rebuild did
    /// not help: most likely the System Audio Recording permission is denied.
    case suspectNoPermission
}

public enum RebuildReason: String, Sendable, Codable {
    case noBuffers, allZeroBuffers, defaultOutputChanged, sampleRateChanged,
         streamFormatChanged, frameRateMismatch, targetRestarted, inputDeviceChanged, manual
}

/// What a recording is aimed at: which app, and which audio objects to tap.
public struct CallTarget: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable { case app, meeting, chat, browser }

    /// `AppCatalog` entry id, e.g. "zoom".
    public let catalogID: String
    /// Display name, e.g. "Zoom".
    public let appName: String
    /// The app's main bundle ID, e.g. "us.zoom.xos".
    public let bundleID: String
    public let kind: Kind
    /// Main PID of the app (the browser's main process for browsers).
    public let pid: pid_t
    /// Audio objects at detection time; recording re-resolves them on rebuild.
    public let objectIDs: [AudioObjectID]

    public init(catalogID: String, appName: String, bundleID: String, kind: Kind,
                pid: pid_t, objectIDs: [AudioObjectID]) {
        self.catalogID = catalogID
        self.appName = appName
        self.bundleID = bundleID
        self.kind = kind
        self.pid = pid
        self.objectIDs = objectIDs
    }
}

/// Whether an optional engine (speech model, summarizer) can run here.
public enum Availability: Sendable, Equatable {
    case ready
    /// The model must be downloaded first; `prepare()` does it.
    case needsDownload
    case unsupported(reason: String)
}

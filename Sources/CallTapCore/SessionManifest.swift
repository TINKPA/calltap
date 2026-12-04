import Foundation

/// `session.json`: the source of truth for one recorded session (§5.5).
/// The folder name is only for people.
public struct SessionManifest: Codable, Sendable, Equatable, Identifiable {
    public static let currentSchema = 1

    public var schema: Int
    public var id: UUID
    /// "Zoom"
    public var app: String
    /// "us.zoom.xos"
    public var bundleID: String
    public var startedAt: Date
    public var endedAt: Date?
    public var tracks: [TrackEntry]
    public var detection: DetectionInfo
    public var transcript: ArtifactStatus
    public var summary: ArtifactStatus
    public var hook: HookStatus?
    public var userTitle: String?
    public var tags: [String]

    public init(id: UUID = UUID(), app: String, bundleID: String, startedAt: Date,
                detection: DetectionInfo) {
        self.schema = Self.currentSchema
        self.id = id
        self.app = app
        self.bundleID = bundleID
        self.startedAt = startedAt
        self.endedAt = nil
        self.tracks = []
        self.detection = detection
        self.transcript = .pending
        self.summary = .pending
        self.hook = nil
        self.userTitle = nil
        self.tags = []
    }

    /// Encoder/decoder used for every `session.json`, so files diff cleanly.
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

public struct TrackEntry: Codable, Sendable, Equatable {
    public enum Name: String, Codable, Sendable { case remote, mic }
    public enum Codec: String, Codable, Sendable { case caf, aac }

    public var name: Name
    /// File name inside the session folder, e.g. "remote.m4a".
    public var file: String
    public var duration: Double
    public var peakDB: Double
    public var codec: Codec
    /// Input device used (mic track only), e.g. "MacBook Pro Microphone".
    public var inputDevice: String?
    public var filledSilenceSeconds: Double
    public var rebuilds: Int
    /// Why compressing this track to AAC was refused (the CAF is kept); nil when it was not.
    public var compressionError: String?

    public init(name: Name, file: String, duration: Double = 0, peakDB: Double = -120,
                codec: Codec = .caf, inputDevice: String? = nil,
                filledSilenceSeconds: Double = 0, rebuilds: Int = 0) {
        self.name = name
        self.file = file
        self.duration = duration
        self.peakDB = peakDB
        self.codec = codec
        self.inputDevice = inputDevice
        self.filledSilenceSeconds = filledSilenceSeconds
        self.rebuilds = rebuilds
    }
}

public struct DetectionInfo: Codable, Sendable, Equatable {
    public enum StartMode: String, Codable, Sendable { case ask, auto, manual }

    public var mode: StartMode
    /// Which rule started it, e.g. "micAloneStarts", "output+mic", "webrtcAssertion", "manual".
    public var trigger: String
    /// Set when the session ends, e.g. "callEnded".
    public var stopReason: String?
    /// Health flags seen during the session, e.g. ["suspectNoPermission"].
    public var healthFlags: [String]
    /// Me-segments dropped as speakerphone echo (§5.6).
    public var echoSegmentsDropped: Int?

    public init(mode: StartMode, trigger: String, stopReason: String? = nil,
                healthFlags: [String] = [], echoSegmentsDropped: Int? = nil) {
        self.mode = mode
        self.trigger = trigger
        self.stopReason = stopReason
        self.healthFlags = healthFlags
        self.echoSegmentsDropped = echoSegmentsDropped
    }
}

/// State of a derived file (transcript, summary).
public enum ArtifactStatus: Codable, Sendable, Equatable {
    case pending
    case done(file: String, engine: String, locale: String?)
    case failed(message: String)
    case unavailable(reason: String)
}

/// Result of the post-session hook (§5.8).
public struct HookStatus: Codable, Sendable, Equatable {
    public var exitCode: Int32?
    /// Last 4 KB of stderr.
    public var stderrTail: String
    public var duration: Double
    public var timedOut: Bool
    public var ranAt: Date

    public init(exitCode: Int32?, stderrTail: String, duration: Double, timedOut: Bool, ranAt: Date) {
        self.exitCode = exitCode
        self.stderrTail = stderrTail
        self.duration = duration
        self.timedOut = timedOut
        self.ranAt = ranAt
    }
}

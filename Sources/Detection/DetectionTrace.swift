import CallTapCore
import Foundation

/// One once-a-second level reading from the live tracks, as fed to `CallDetector.observeLevels`.
public struct LevelSample: Sendable, Codable, Equatable {
    public var time: TimeInterval
    public var remoteDB: Double
    public var micDB: Double
    public var health: TrackHealth

    public init(time: TimeInterval, remoteDB: Double, micDB: Double, health: TrackHealth = .ok) {
        self.time = time
        self.remoteDB = remoteDB
        self.micDB = micDB
        self.health = health
    }
}

/// One line of a detection trace: a snapshot plus the level readings that
/// arrived since the previous one.
///
/// Encoded flat (the snapshot's own keys plus `levels`), so every line is
/// also a plain `AudioSnapshot` for tools that only read snapshots.
public struct TraceEntry: Sendable, Codable {
    public var snapshot: AudioSnapshot
    public var levels: [LevelSample]

    public init(snapshot: AudioSnapshot, levels: [LevelSample] = []) {
        self.snapshot = snapshot
        self.levels = levels
    }

    private enum CodingKeys: String, CodingKey { case levels }

    public init(from decoder: any Decoder) throws {
        snapshot = try AudioSnapshot(from: decoder)
        levels = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([LevelSample].self, forKey: .levels) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        try snapshot.encode(to: encoder)
        if !levels.isEmpty {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(levels, forKey: .levels)
        }
    }
}

/// One action the detector produced during a replay, with the snapshot time it happened at.
public struct ReplayEvent: Sendable, Codable, Equatable, CustomStringConvertible {
    public var time: TimeInterval
    public var action: DetectorAction

    public init(time: TimeInterval, action: DetectorAction) {
        self.time = time
        self.action = action
    }

    public var description: String { String(format: "%9.1f  ", time) + action.description }
}

/// Detection traces: the JSONL format bug reports and the incident fixtures
/// use (§10), and a replay that runs `CallDetector` over one.
public enum DetectionTrace {
    /// A line of a trace that is not a snapshot.
    public struct LineError: Error, CustomStringConvertible, Sendable {
        /// 1-based.
        public let line: Int
        public let reason: String
        public var description: String { "line \(line): \(reason)" }
    }

    /// Decode a JSONL trace; blank lines are skipped. Throws `LineError` naming the first bad line.
    public static func decode(jsonl: String) throws -> [TraceEntry] {
        let decoder = JSONDecoder()
        var entries: [TraceEntry] = []
        for (n, line) in jsonl.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where !line.allSatisfy(\.isWhitespace) {
            do {
                entries.append(try decoder.decode(TraceEntry.self, from: Data(line.utf8)))
            } catch {
                throw LineError(line: n + 1, reason: String(describing: error))
            }
        }
        return entries
    }

    /// Encode entries as JSONL, one entry per line, keys sorted so traces diff cleanly.
    public static func encode(_ entries: [TraceEntry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try entries.map { String(decoding: try encoder.encode($0), as: UTF8.self) + "\n" }.joined()
    }

    public static func read(_ url: URL) throws -> [TraceEntry] {
        try decode(jsonl: String(contentsOf: url, encoding: .utf8))
    }

    public static func write(_ entries: [TraceEntry], to url: URL) throws {
        try Data(encode(entries).utf8).write(to: url, options: .atomic)
    }

    /// Run a fresh detector over `entries`, playing the session controller the
    /// simplest way: a start action begins a recording at that snapshot's
    /// time, a stop or discard ends it. Levels are fed before each snapshot.
    public static func replay(_ entries: [TraceEntry], catalog: AppCatalog, tuning: DetectorTuning = .default,
                              ownPIDs: Set<pid_t> = []) -> [ReplayEvent] {
        var detector = CallDetector(catalog: catalog, tuning: tuning)
        detector.ownPIDs = ownPIDs
        var recording: RecordingState?
        var events: [ReplayEvent] = []
        for entry in entries {
            for level in entry.levels {
                detector.observeLevels(remoteDB: level.remoteDB, micDB: level.micDB, health: level.health, at: level.time)
            }
            let time = entry.snapshot.time
            for action in detector.step(entry.snapshot, recording: recording) {
                events.append(ReplayEvent(time: time, action: action))
                switch action {
                case let .startRecording(target, _): recording = RecordingState(target: target, startedAt: time)
                case .stopRecording, .discardRecording: recording = nil
                case .suppress, .unsuppress, .warnNoPermission: break
                }
            }
        }
        return events
    }
}

/// The last few minutes of snapshots and levels, kept in memory so the app's
/// "Save detection trace" command can write what led up to a wrong decision.
public struct DetectionTraceBuffer: Sendable {
    /// Entries older than this (relative to the newest) are dropped.
    public let window: TimeInterval
    public private(set) var entries: [TraceEntry] = []
    private var pendingLevels: [LevelSample] = []

    public init(window: TimeInterval = 15 * 60) {
        self.window = window
    }

    /// Levels are attached to the next snapshot, which is when the detector acts on them.
    public mutating func record(_ level: LevelSample) {
        pendingLevels.append(level)
    }

    public mutating func record(_ snapshot: AudioSnapshot) {
        entries.append(TraceEntry(snapshot: snapshot, levels: pendingLevels))
        pendingLevels = []
        let cutoff = snapshot.time - window
        if let firstKept = entries.firstIndex(where: { $0.snapshot.time >= cutoff }), firstKept > 0 {
            entries.removeFirst(firstKept)
        }
    }

    public func write(to url: URL) throws {
        try DetectionTrace.write(entries, to: url)
    }
}

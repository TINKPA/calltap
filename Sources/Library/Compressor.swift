import CallTapCore
import Foundation

/// CAF → AAC after a session ends (§5.5): remote stereo 96 kbps, mic mono 64 kbps,
/// via AVFoundation (no ffmpeg). Replaces the CAF only when durations match
/// within max(0.5 s, 0.1 %); the CAF goes to the Trash, never deleted.
///
/// Recording writes CAF because it survives a crash; one hour of two-track
/// 48 kHz Float32 is about 2.8 GB, AAC about 70 MB.
public enum Compressor {
    /// CAFs at or below this size hold only a header and are skipped.
    public static let headerOnlyBytes = 4096
    /// Wait this long after the last write before compressing.
    public static let settleSeconds: TimeInterval = 120
    /// Health flag prefix earlier builds recorded when a track was refused,
    /// e.g. "compressionFailed.remote". Refusals now go in
    /// `TrackEntry.compressionError`; `compressSession` removes these flags.
    public static let legacyFailureFlagPrefix = "compressionFailed."

    /// Reported per track as a fraction 0…1, or per session over all tracks.
    public typealias ProgressHandler = @Sendable (Double) -> Void

    public enum Failure: Error, Sendable, Equatable, CustomStringConvertible {
        /// The CAF was written to less than `settleSeconds` ago; try again later.
        case notSettled(secondsLeft: TimeInterval)
        /// The encoded file's length differs from the source's; the CAF was kept.
        case durationMismatch(source: Double, encoded: Double)
        case unreadable(String)
        case encodingFailed(String)

        public var description: String {
            switch self {
            case .notSettled(let s): String(format: "still being written; retry in %.0f s", s)
            case .durationMismatch(let a, let b): String(format: "duration mismatch: %.2f s → %.2f s", a, b)
            case .unreadable(let m): "unreadable: \(m)"
            case .encodingFailed(let m): "encoding failed: \(m)"
            }
        }
    }

    /// What one `compressSession` call did.
    public struct SessionResult: Sendable, Equatable {
        public var compressed: [TrackEntry.Name] = []
        /// Header-only CAFs (no audio) and tracks that were already AAC.
        public var skipped: [TrackEntry.Name] = []
        public var failed: [TrackEntry.Name: Failure] = [:]
        public var bytesSaved: Int64 = 0

        public init(compressed: [TrackEntry.Name] = [], skipped: [TrackEntry.Name] = [],
                    failed: [TrackEntry.Name: Failure] = [:], bytesSaved: Int64 = 0) {
            self.compressed = compressed
            self.skipped = skipped
            self.failed = failed
            self.bytesSaved = bytesSaved
        }
    }

    public static func durationsMatch(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= max(0.5, 0.001 * max(a, b))
    }

    /// Compresses one track with the user's Trash and the default settle time.
    public static func compress(track: TrackEntry, in folder: URL) async throws -> TrackEntry {
        try await compress(track: track, in: folder, trasher: .system)
    }

    /// Compresses one CAF track in `folder` and returns its updated entry
    /// (file, codec, duration). Returns `track` unchanged when there is
    /// nothing to do (already AAC, or a header-only CAF).
    ///
    /// Order on success: encode to a hidden temp file, verify the duration,
    /// rename it to `<track>.m4a`, then trash the CAF. Any crash leaves either
    /// the CAF or both files, never neither. Throws `Failure`, or
    /// `CancellationError` (the temp file is trashed; the CAF is untouched).
    public static func compress(track: TrackEntry, in folder: URL, trasher: Trasher,
                                now: Date = Date(), settle: TimeInterval = settleSeconds,
                                progress: ProgressHandler? = nil) async throws -> TrackEntry {
        try await compress(track: track, in: folder, trasher: trasher, now: now, settle: settle,
                           verify: durationsMatch, progress: progress)
    }

    /// `verify` is injectable so tests can drive the refusal path.
    static func compress(track: TrackEntry, in folder: URL, trasher: Trasher, now: Date,
                         settle: TimeInterval, verify: @escaping @Sendable (Double, Double) -> Bool,
                         progress: ProgressHandler?) async throws -> TrackEntry {
        guard track.codec == .caf else { return track }
        let fm = FileManager.default
        let source = folder.appendingPathComponent(track.file)
        let info = try fileInfo(source)
        if info.size <= Int64(headerOnlyBytes) { return track }
        let age = now.timeIntervalSince(info.modified)
        if age < settle { throw Failure.notSettled(secondsLeft: settle - age) }

        let stem = (track.file as NSString).deletingPathExtension
        let temp = folder.appendingPathComponent(".\(stem).encoding.m4a")
        let destination = folder.appendingPathComponent("\(stem).m4a")
        if fm.fileExists(atPath: temp.path) { try trasher.trash(temp) }   // left by a crash

        let durations: (source: Double, encoded: Double)
        do {
            durations = try await AudioWork.run { isCancelled in
                let sourceSeconds = try AACEncoder.encode(source: source, to: temp, role: track.name,
                                                          progress: { progress?($0) }, isCancelled: isCancelled)
                return (sourceSeconds, try AudioWork.duration(of: temp))
            }
        } catch {
            if fm.fileExists(atPath: temp.path) { _ = try? trasher.trash(temp) }
            if error is CancellationError || error is Failure { throw error }
            throw Failure.encodingFailed(String(describing: error))
        }
        guard verify(durations.source, durations.encoded) else {
            _ = try? trasher.trash(temp)
            Log.library.error("""
                kept \(track.file, privacy: .public): \
                \(durations.source, privacy: .public) s vs \(durations.encoded, privacy: .public) s
                """)
            throw Failure.durationMismatch(source: durations.source, encoded: durations.encoded)
        }
        if fm.fileExists(atPath: destination.path) { try trasher.trash(destination) }  // stale attempt
        try fm.moveItem(at: temp, to: destination)
        // Keep the recording's time so Finder sorts by when the call happened.
        try? fm.setAttributes([.modificationDate: info.modified], ofItemAtPath: destination.path)
        try trasher.trash(source)

        var updated = track
        updated.file = destination.lastPathComponent
        updated.codec = .aac
        updated.duration = durations.encoded
        return updated
    }

    /// Compresses every CAF track of a session and updates its manifest.
    ///
    /// Throws `Failure.notSettled` before touching anything if any CAF is
    /// still being written. A refused track keeps its CAF and the reason goes
    /// in its `TrackEntry.compressionError` (cleared by a later success); the
    /// other tracks still compress.
    /// Also repairs the two crash states: a manifest naming a CAF that was
    /// already replaced by an m4a, and a CAF left next to its finished m4a.
    public static func compressSession(_ id: UUID, in store: SessionStore, now: Date = Date(),
                                       settle: TimeInterval = settleSeconds,
                                       progress: ProgressHandler? = nil) async throws -> SessionResult {
        try await compressSession(id, in: store, now: now, settle: settle, verify: durationsMatch, progress: progress)
    }

    static func compressSession(_ id: UUID, in store: SessionStore, now: Date, settle: TimeInterval,
                                verify: @escaping @Sendable (Double, Double) -> Bool,
                                progress: ProgressHandler?) async throws -> SessionResult {
        let folder = try await store.folder(for: id).url
        let manifest = try await store.manifest(for: id)
        let trasher = store.trasher

        // Settle check and progress weights, before any change.
        var weights: [TrackEntry.Name: Double] = [:]
        for track in manifest.tracks where track.codec == .caf {
            let url = folder.appendingPathComponent(track.file)
            guard let info = try? fileInfo(url), info.size > Int64(headerOnlyBytes) else { continue }
            let age = now.timeIntervalSince(info.modified)
            if age < settle { throw Failure.notSettled(secondsLeft: settle - age) }
            weights[track.name] = Double(info.size)
        }
        let totalWeight = max(weights.values.reduce(0, +), 1)
        var doneWeight = 0.0

        var result = SessionResult()
        var tracks = manifest.tracks
        // Cancellation (or an I/O error) stops the loop, but tracks already
        // finished are still recorded below so the manifest matches the disk.
        var interruption: Error?
        for (i, track) in tracks.enumerated() {
            let stem = (track.file as NSString).deletingPathExtension
            let caf = folder.appendingPathComponent("\(stem).caf")
            let m4a = folder.appendingPathComponent("\(stem).m4a")
            do {
                switch track.codec {
                case .aac:
                    try trashLeftoverCAF(caf, besides: m4a, trasher: trasher)
                    result.skipped.append(track.name)
                case .caf where !exists(caf) && exists(m4a):
                    tracks[i] = try await adopt(m4a, for: track)
                    result.compressed.append(track.name)
                case .caf:
                    guard let weight = weights[track.name] else {
                        result.skipped.append(track.name)
                        continue
                    }
                    let before = (try? fileInfo(caf).size) ?? 0
                    let base = doneWeight
                    doneWeight += weight
                    do {
                        tracks[i] = try await compress(
                            track: track, in: folder, trasher: trasher, now: now, settle: settle, verify: verify,
                            progress: { progress?((base + $0 * weight) / totalWeight) })
                        result.compressed.append(track.name)
                        result.bytesSaved += before - ((try? fileInfo(m4a).size) ?? 0)
                    } catch let failure as Failure {
                        result.failed[track.name] = failure
                    }
                }
            } catch {
                interruption = error
                break
            }
        }

        let changed = Dictionary(tracks.filter { result.compressed.contains($0.name) }.map { ($0.name, $0) },
                                 uniquingKeysWith: { first, _ in first })
        let outcome = result
        try await store.update(id) { m in
            for (i, track) in m.tracks.enumerated() {
                if var replacement = changed[track.name] {
                    replacement.compressionError = nil
                    m.tracks[i] = replacement
                } else if let failure = outcome.failed[track.name] {
                    m.tracks[i].compressionError = failure.description
                }
            }
            m.detection.healthFlags.removeAll { $0.hasPrefix(legacyFailureFlagPrefix) }
        }
        if let interruption { throw interruption }
        progress?(1)
        return result
    }

    // MARK: - Helpers

    /// A manifest still names the CAF but the m4a already replaced it: record the m4a.
    private static func adopt(_ m4a: URL, for track: TrackEntry) async throws -> TrackEntry {
        let duration = try await AudioWork.run { _ in try AudioWork.duration(of: m4a) }
        var updated = track
        updated.file = m4a.lastPathComponent
        updated.codec = .aac
        updated.duration = duration
        return updated
    }

    /// A CAF left beside its finished m4a (crash after the manifest update):
    /// trash it only if the two still match.
    private static func trashLeftoverCAF(_ caf: URL, besides m4a: URL, trasher: Trasher) throws {
        guard exists(caf), exists(m4a),
              let a = try? AudioWork.duration(of: caf), let b = try? AudioWork.duration(of: m4a),
              durationsMatch(a, b)
        else { return }
        try trasher.trash(caf)
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private static func fileInfo(_ url: URL) throws -> (size: Int64, modified: Date) {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values.fileSize, let modified = values.contentModificationDate else {
            throw Failure.unreadable(url.lastPathComponent)
        }
        return (Int64(size), modified)
    }
}

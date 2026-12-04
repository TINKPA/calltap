import CallTapCore
import Foundation

/// CAF → AAC after a session ends (§5.5): remote stereo 96 kbps, mic mono 64 kbps,
/// via AVFoundation (no ffmpeg). Replaces the CAF only when durations match
/// within max(0.5 s, 0.1 %); the CAF goes to the Trash, never deleted.
public enum Compressor {
    /// CAFs at or below this size hold only a header and are skipped.
    public static let headerOnlyBytes = 4096
    /// Wait this long after the last write before compressing.
    public static let settleSeconds: TimeInterval = 120

    public static func durationsMatch(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= max(0.5, 0.001 * max(a, b))
    }

    public static func compress(track: TrackEntry, in folder: URL) async throws -> TrackEntry {
        throw NotImplemented("Compressor.compress")
    }
}

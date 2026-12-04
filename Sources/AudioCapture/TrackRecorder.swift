import CallTapCore
import CoreAudio
import Foundation

/// Which audio objects the remote track taps. `resolve` re-reads them on every
/// rebuild, because apps restart helpers mid-call (§5.2).
public struct TapTargets: Sendable {
    public let objectIDs: [AudioObjectID]
    /// Used for `isProcessRestoreEnabled` on macOS 26+; never for browsers.
    public let bundleIDs: [String]
    public let resolve: @Sendable () -> [AudioObjectID]

    public init(objectIDs: [AudioObjectID], bundleIDs: [String],
                resolve: @escaping @Sendable () -> [AudioObjectID]) {
        self.objectIDs = objectIDs
        self.bundleIDs = bundleIDs
        self.resolve = resolve
    }
}

/// Summary of one finished track; copied into the manifest's `TrackEntry`.
public struct TrackStats: Sendable, Codable, Equatable {
    public var duration: Double
    public var filledSilenceSeconds: Double
    public var rebuilds: Int
    public var rebuildReasons: [RebuildReason]
    public var peakDB: Double

    public init(duration: Double = 0, filledSilenceSeconds: Double = 0, rebuilds: Int = 0,
                rebuildReasons: [RebuildReason] = [], peakDB: Double = -120) {
        self.duration = duration
        self.filledSilenceSeconds = filledSilenceSeconds
        self.rebuilds = rebuilds
        self.rebuildReasons = rebuildReasons
        self.peakDB = peakDB
    }
}

/// Records one track (remote or mic) into a CAF, aligned to a shared host time `t0`.
///
/// Phase 2 fills this in from the prototype's `TapRecorder` / `MicRecorder`
/// with the extended stall rule (no buffers **or** all-zero buffers for 3 s →
/// full rebuild), sample-rate/format rebuilds, and the "never open an idle
/// Bluetooth mic" rule. The IO block only copies samples into a `RingBuffer`.
public final class TrackRecorder: @unchecked Sendable {
    public enum Kind: Sendable { case remote(TapTargets), microphone }

    public let kind: Kind
    public let url: URL
    public let t0: UInt64

    /// Peak dBFS once per second; -120 means digital silence.
    public let levels: AsyncStream<Double>
    /// `.ok`, `.rebuilt(reason)`, `.suspectNoPermission`.
    public let health: AsyncStream<TrackHealth>

    private let levelContinuation: AsyncStream<Double>.Continuation
    private let healthContinuation: AsyncStream<TrackHealth>.Continuation

    private init(kind: Kind, url: URL, t0: UInt64) {
        self.kind = kind
        self.url = url
        self.t0 = t0
        (levels, levelContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
        (health, healthContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(8))
    }

    public static func remote(targets: TapTargets, url: URL, t0: UInt64) throws -> TrackRecorder {
        throw NotImplemented("TrackRecorder.remote")
    }

    public static func microphone(url: URL, t0: UInt64) throws -> TrackRecorder {
        throw NotImplemented("TrackRecorder.microphone")
    }

    /// Pads the file with silence up to `hostTime`, closes it and returns its stats.
    public func stop(at hostTime: UInt64) -> TrackStats {
        levelContinuation.finish()
        healthContinuation.finish()
        return TrackStats()
    }

    #if DEBUG
    /// Pretend no buffers arrive, to exercise the stall rebuild.
    public func simulateStall() {}
    /// Pretend every buffer is exact zero, to exercise the zero-buffer rule.
    public func simulateZeros() {}
    #endif
}

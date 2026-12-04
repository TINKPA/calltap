import CallTapCore
import Foundation

/// Places each buffer by host time relative to `t0`, fills gaps with silence,
/// and pads to a common stop time so both tracks end at the same frame (§3).
/// Runs on the writer queue, never on the audio IO thread.
///
/// This type only decides *where* frames go; it does no I/O, so the rules are
/// unit-tested with synthetic timestamps. The file side (`TrackFile`) applies
/// each ``Placement`` in order: write `silence` zero frames, skip the first
/// `skip` frames of the chunk, write the next `write` frames.
///
/// Rules:
/// - A chunk whose ideal start is within ``tolerance`` of the file's end is
///   appended contiguously, so timestamp jitter never produces clicks.
/// - A later chunk (a gap: the app sent nothing, the tap was rebuilt, the ring
///   overflowed) gets silence in front of it.
/// - An earlier chunk (the file ran ahead, e.g. after drift) loses its
///   overlapping head, so the track never drifts away from wall clock by more
///   than ``tolerance``.
/// - After ``end(at:)`` nothing is written past the stop frame, and
///   ``finish()`` pads up to it. Two tracks stopped at the same host time
///   therefore have the same duration, to the frame.
public struct AlignedWriter: Sendable {
    public let sampleRate: Double
    public let channels: Int
    public let t0: UInt64
    /// Largest timing error absorbed without inserting silence or trimming.
    public var tolerance: Double = 0.1

    /// Frames placed in the file so far (audio and silence).
    public private(set) var framesWritten: Int64 = 0
    /// Silence inserted for gaps and the final pad.
    public private(set) var filledSilenceFrames: Int64 = 0
    /// Frames dropped because they overlapped what was already written or
    /// fell after the stop frame.
    public private(set) var discardedFrames: Int64 = 0
    /// Set by ``end(at:)``.
    public private(set) var stopFrame: Int64?

    /// What to do with one chunk.
    public struct Placement: Sendable, Equatable {
        public var silence: Int64
        public var skip: Int
        public var write: Int

        public init(silence: Int64, skip: Int, write: Int) {
            self.silence = silence
            self.skip = skip
            self.write = write
        }
    }

    public init(sampleRate: Double, channels: Int, t0: UInt64) {
        self.sampleRate = sampleRate
        self.channels = channels
        self.t0 = t0
    }

    /// Frame index at which a buffer stamped `hostTime` belongs.
    public func frameIndex(forHostTime hostTime: UInt64) -> Int64 {
        let seconds = HostTime.seconds(from: t0, to: hostTime)
        return Int64((seconds * sampleRate).rounded())
    }

    public var duration: Double { Double(framesWritten) / sampleRate }
    public var filledSilenceSeconds: Double { Double(filledSilenceFrames) / sampleRate }

    /// Decides where a chunk of `frames` frames stamped `hostTime` goes, and
    /// advances the file position accordingly.
    public mutating func place(frames: Int, hostTime: UInt64) -> Placement {
        guard frames > 0 else { return Placement(silence: 0, skip: 0, write: 0) }
        let ideal = frameIndex(forHostTime: hostTime)
        let slack = Int64((tolerance * sampleRate).rounded())
        var placement = Placement(silence: 0, skip: 0, write: frames)
        let offset = ideal - framesWritten
        if offset > slack {
            placement.silence = offset
        } else if offset < -slack {
            placement.skip = Int(min(-offset, Int64(frames)))
            placement.write = frames - placement.skip
        }
        if let stop = stopFrame {
            let room = max(0, stop - framesWritten)
            placement.silence = min(placement.silence, room)
            placement.write = Int(min(Int64(placement.write), room - placement.silence))
        }
        filledSilenceFrames += placement.silence
        discardedFrames += Int64(frames - placement.write)
        framesWritten += placement.silence + Int64(placement.write)
        return placement
    }

    /// Fixes the stop frame; later placements are clipped to it.
    public mutating func end(at hostTime: UInt64) {
        stopFrame = max(0, frameIndex(forHostTime: hostTime))
    }

    /// Silence frames needed to reach the stop frame. Call after ``end(at:)``
    /// and after the last chunk has been placed.
    public mutating func finish() -> Int64 {
        guard let stop = stopFrame else { return 0 }
        let pad = max(0, stop - framesWritten)
        filledSilenceFrames += pad
        framesWritten += pad
        return pad
    }
}

/// Mach host-time conversions.
public enum HostTime {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public static var now: UInt64 { mach_absolute_time() }

    public static func seconds(from start: UInt64, to end: UInt64) -> Double {
        let ticks = end >= start ? Double(end - start) : -Double(start - end)
        return ticks * Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }

    /// Host ticks spanning `seconds` (negative values clamp to zero).
    public static func ticks(forSeconds seconds: Double) -> UInt64 {
        guard seconds > 0 else { return 0 }
        return UInt64(seconds * 1_000_000_000 * Double(timebase.denom) / Double(timebase.numer))
    }
}

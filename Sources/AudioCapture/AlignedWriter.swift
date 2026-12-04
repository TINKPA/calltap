import CallTapCore
import Foundation

/// Places each buffer by host time relative to `t0`, fills gaps with silence,
/// and pads to a common stop time so both tracks end at the same frame (§3).
/// Runs on the writer queue, never on the audio IO thread.
public struct AlignedWriter: Sendable {
    public let sampleRate: Double
    public let channels: Int
    public let t0: UInt64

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
}

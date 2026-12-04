import Accelerate

/// Peak levels in dBFS, as reported on `TrackRecorder.levels` and in `TrackStats`.
public enum Level {
    /// Reserved for exact digital zero, the signature of a denied System Audio
    /// permission or a stuck tap (§5.2).
    public static let silence = -120.0
    /// Quietest value a non-zero signal reports, so it never reads as `silence`.
    public static let quietestSignal = -119.0

    /// dBFS of a linear peak: -120 for exact zero, otherwise at least -119.
    public static func dBFS(peak: Float) -> Double {
        guard peak > 0 else { return silence }
        return max(quietestSignal, 20 * log10(Double(peak)))
    }

    /// Largest absolute sample value in `count` samples.
    public static func peak(of samples: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var result: Float = 0
        vDSP_maxmgv(samples, 1, &result, vDSP_Length(count))
        return result
    }
}

/// Measures the frame rate a stream really delivers, from chunk host times,
/// so a device labelled 48 kHz that delivers 16 kHz (Bluetooth HFP) is caught
/// (§5.2). Pure: fed by the writer queue, tested with synthetic chunks.
public struct RateEstimator: Sendable {
    /// Chunk starts further apart than this begin a new window (IO paused,
    /// rebuild). One IO cycle is far shorter, even at 16 kHz.
    public var maxGapSeconds = 0.5

    private var firstHostTime: UInt64?
    private var lastHostTime: UInt64 = 0
    private var lastFrames = 0
    /// Frames before the last chunk, i.e. delivered between first and last start.
    private var framesBeforeLast: Int64 = 0

    public init() {}

    /// Seconds covered by the current window.
    public var span: Double {
        guard let first = firstHostTime else { return 0 }
        return HostTime.seconds(from: first, to: lastHostTime)
    }

    /// Frames per second delivered in the current window, or nil when it is
    /// too short to say.
    public var measuredRate: Double? {
        let seconds = span
        guard seconds > 0.5 else { return nil }
        return Double(framesBeforeLast) / seconds
    }

    public mutating func add(frames: Int, hostTime: UInt64) {
        guard frames > 0 else { return }
        if firstHostTime != nil,
           hostTime < lastHostTime || HostTime.seconds(from: lastHostTime, to: hostTime) > maxGapSeconds {
            reset()
        }
        if firstHostTime == nil {
            firstHostTime = hostTime
        } else {
            framesBeforeLast += Int64(lastFrames)
        }
        lastHostTime = hostTime
        lastFrames = frames
    }

    public mutating func reset() {
        firstHostTime = nil
        lastFrames = 0
        framesBeforeLast = 0
    }
}

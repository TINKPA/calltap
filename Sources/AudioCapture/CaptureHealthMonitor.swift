import CallTapCore

/// Decides when a track must be rebuilt and when to suspect a missing System
/// Audio permission (§5.2). Pure: the recorder feeds it one ``Tick`` per
/// second and acts on the verdicts, tests feed it synthetic ticks.
///
/// Rules:
/// - **Stall.** While the target is active (remote: the tapped app reports
///   `IsRunningOutput`; mic: a device is open), ``Tuning/stallSeconds`` with no
///   buffers, or (if ``Tuning/detectsZeroBuffers``) with only exact-zero
///   buffers, asks for a full rebuild. If the problem persists, each further
///   rebuild waits twice as long, up to ``Tuning/maxBackoffSeconds``, so a
///   denied permission does not thrash the audio server.
/// - **Frame rate.** A measured rate off the declared one by more than
///   ``Tuning/rateTolerance`` asks for a rebuild, at most
///   ``Tuning/maxRateRebuilds`` times in a row.
/// - **Permission.** ``Tuning/suspectSeconds`` of active-but-silent time with
///   at least one rebuild in between reports `.suspectNoPermission` once;
///   real audio afterwards reports `.recovered`.
public struct CaptureHealthMonitor: Sendable {
    public struct Tuning: Sendable, Equatable {
        public var stallSeconds = 3.0
        public var maxBackoffSeconds = 60.0
        public var suspectSeconds = 60.0
        public var rateWindowSeconds = 10.0
        public var rateTolerance = 0.04
        public var maxRateRebuilds = 3
        /// Exact-zero buffers count as a stall (remote track only: a muted
        /// microphone legitimately delivers zeros on some devices).
        public var detectsZeroBuffers = true

        public init() {}

        public static let remote = Tuning()
        public static let microphone: Tuning = {
            var tuning = Tuning()
            tuning.detectsZeroBuffers = false
            return tuning
        }()
    }

    /// What happened during the last interval.
    public struct Tick: Sendable, Equatable {
        public var seconds: Double
        public var targetActive: Bool
        public var frames: Int
        /// Any sample in those frames was not exactly zero.
        public var nonZero: Bool
        /// From ``RateEstimator``, when its window is long enough.
        public var measuredRate: Double?
        public var declaredRate: Double

        public init(seconds: Double, targetActive: Bool, frames: Int, nonZero: Bool,
                    measuredRate: Double? = nil, declaredRate: Double) {
            self.seconds = seconds
            self.targetActive = targetActive
            self.frames = frames
            self.nonZero = nonZero
            self.measuredRate = measuredRate
            self.declaredRate = declaredRate
        }
    }

    public enum Verdict: Sendable, Equatable {
        case rebuild(RebuildReason)
        case suspectNoPermission
        case recovered
    }

    public let tuning: Tuning

    /// Active seconds without usable audio since the last rebuild.
    private var quietRun = 0.0
    /// Whether any buffer arrived during `quietRun`.
    private var quietRunHadBuffers = false
    /// Active seconds without non-zero audio, across rebuilds.
    private var silentTotal = 0.0
    /// Rebuilds of any kind since the last non-zero audio.
    private var rebuildsSinceAudio = 0
    /// Stall rebuilds this monitor asked for since the last non-zero audio.
    private var stallStreak = 0
    private var rateStreak = 0
    private var suspected = false

    public init(tuning: Tuning) {
        self.tuning = tuning
    }

    /// Seconds of quiet the next stall rebuild waits for.
    public var currentStallLimit: Double {
        min(tuning.maxBackoffSeconds, tuning.stallSeconds * Double(1 << min(stallStreak, 16)))
    }

    public mutating func observe(_ tick: Tick) -> [Verdict] {
        var verdicts: [Verdict] = []
        let usable = tick.frames > 0 && (tick.nonZero || !tuning.detectsZeroBuffers)

        if tick.frames > 0 && tick.nonZero {
            silentTotal = 0
            rebuildsSinceAudio = 0
            stallStreak = 0
            if suspected {
                suspected = false
                verdicts.append(.recovered)
            }
        }

        if !tick.targetActive || usable {
            quietRun = 0
            quietRunHadBuffers = false
        } else {
            quietRun += tick.seconds
            quietRunHadBuffers = quietRunHadBuffers || tick.frames > 0
        }
        if tick.targetActive && !(tick.frames > 0 && tick.nonZero) {
            silentTotal += tick.seconds
        }

        if tuning.detectsZeroBuffers, !suspected, rebuildsSinceAudio > 0,
           silentTotal >= tuning.suspectSeconds {
            suspected = true
            verdicts.append(.suspectNoPermission)
        }

        if quietRun >= currentStallLimit {
            stallStreak += 1
            verdicts.append(.rebuild(quietRunHadBuffers ? .allZeroBuffers : .noBuffers))
        } else if let measured = tick.measuredRate, tick.declaredRate > 0 {
            if abs(measured / tick.declaredRate - 1) > tuning.rateTolerance {
                if rateStreak < tuning.maxRateRebuilds {
                    rateStreak += 1
                    verdicts.append(.rebuild(.frameRateMismatch))
                }
            } else {
                rateStreak = 0
            }
        }
        return verdicts
    }

    /// Call after every rebuild, whatever triggered it.
    public mutating func noteRebuild() {
        quietRun = 0
        quietRunHadBuffers = false
        rebuildsSinceAudio += 1
    }
}

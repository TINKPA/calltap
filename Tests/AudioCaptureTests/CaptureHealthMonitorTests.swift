@testable import AudioCapture
import CallTapCore
import Testing

@Suite struct CaptureHealthMonitorTests {
    typealias Tick = CaptureHealthMonitor.Tick

    static func tick(active: Bool = true, frames: Int = 48_000, nonZero: Bool = true,
                     measured: Double? = nil) -> Tick {
        Tick(seconds: 1, targetActive: active, frames: frames, nonZero: nonZero,
             measuredRate: measured, declaredRate: 48_000)
    }
    static let noBuffers = tick(frames: 0, nonZero: false)
    static let zeros = tick(nonZero: false)
    static let audio = tick()

    /// Runs ticks, rebuilding whenever asked (as the recorder does), and
    /// returns the verdicts with the second at which each came.
    static func run(_ monitor: inout CaptureHealthMonitor, _ ticks: [Tick]) -> [(Int, CaptureHealthMonitor.Verdict)] {
        var out: [(Int, CaptureHealthMonitor.Verdict)] = []
        for (second, tick) in ticks.enumerated() {
            for verdict in monitor.observe(tick) {
                out.append((second + 1, verdict))
                if case .rebuild = verdict { monitor.noteRebuild() }
            }
        }
        return out
    }

    @Test func healthyAudioNeverRebuilds() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        #expect(Self.run(&monitor, Array(repeating: Self.audio, count: 120)).isEmpty)
    }

    @Test func noBuffersWhileOutputtingRebuildsAfterThreeSeconds() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let verdicts = Self.run(&monitor, [Self.audio] + Array(repeating: Self.noBuffers, count: 3))
        #expect(verdicts.map(\.0) == [4])
        #expect(verdicts.map(\.1) == [.rebuild(.noBuffers)])
    }

    @Test func allZeroBuffersWhileOutputtingRebuild() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let verdicts = Self.run(&monitor, Array(repeating: Self.zeros, count: 3))
        #expect(verdicts.map(\.1) == [.rebuild(.allZeroBuffers)])
    }

    @Test func silenceWhileTargetIsQuietIsNormal() {
        // One person talking in a muted Zoom: the app is not outputting.
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let quiet = Self.tick(active: false, nonZero: false)
        let idle = Self.tick(active: false, frames: 0, nonZero: false)
        #expect(Self.run(&monitor, Array(repeating: quiet, count: 100) + Array(repeating: idle, count: 100)).isEmpty)
    }

    @Test func targetStoppingResetsTheStallWindow() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let quiet = Self.tick(active: false, nonZero: false)
        let ticks = [Self.zeros, Self.zeros, quiet, Self.zeros, Self.zeros, quiet]
        #expect(Self.run(&monitor, ticks).isEmpty)
    }

    @Test func persistentZerosBackOffThenSuspectPermissionOnce() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let verdicts = Self.run(&monitor, Array(repeating: Self.zeros, count: 200))
        let rebuildTimes = verdicts.filter { $0.1 == .rebuild(.allZeroBuffers) }.map(\.0)
        // 3 s, then 6, 12, 24, 48, then capped at 60.
        #expect(rebuildTimes == [3, 9, 21, 45, 93, 153])
        let suspects = verdicts.filter { $0.1 == .suspectNoPermission }.map(\.0)
        #expect(suspects == [60])
    }

    @Test func noSuspicionWithoutARebuild() {
        // Event rebuilds count too, but here nothing rebuilt: the monitor
        // must have tried a rebuild before blaming the permission.
        var monitor = CaptureHealthMonitor(tuning: .remote)
        var suspected = false
        for _ in 0..<70 {
            let verdicts = monitor.observe(Self.zeros)
            suspected = suspected || verdicts.contains(.suspectNoPermission)
        }
        #expect(!suspected)
    }

    @Test func realAudioAfterSuspicionRecovers() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let verdicts = Self.run(&monitor, Array(repeating: Self.zeros, count: 61) + [Self.audio])
        #expect(verdicts.last?.1 == .recovered)
        #expect(monitor.currentStallLimit == 3)
    }

    @Test func audioResetsTheBackoff() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        _ = Self.run(&monitor, Array(repeating: Self.zeros, count: 10))
        #expect(monitor.currentStallLimit > 3)
        _ = Self.run(&monitor, [Self.audio])
        #expect(monitor.currentStallLimit == 3)
    }

    @Test func microphoneIgnoresZerosButNotMissingBuffers() {
        var monitor = CaptureHealthMonitor(tuning: .microphone)
        #expect(Self.run(&monitor, Array(repeating: Self.zeros, count: 120)).isEmpty)
        let verdicts = Self.run(&monitor, Array(repeating: Self.noBuffers, count: 3))
        #expect(verdicts.map(\.1) == [.rebuild(.noBuffers)])
    }

    @Test func frameRateMismatchRebuildsAtMostThreeTimesInARow() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        // Bluetooth HFP: 16 kHz delivered, 48 kHz declared.
        let wrong = Self.tick(measured: 16_000)
        let verdicts = Self.run(&monitor, Array(repeating: wrong, count: 5))
        #expect(verdicts.map(\.1) == Array(repeating: .rebuild(.frameRateMismatch), count: 3))
        // A good window re-arms the check.
        _ = Self.run(&monitor, [Self.tick(measured: 48_010)])
        #expect(Self.run(&monitor, [wrong]).map(\.1) == [.rebuild(.frameRateMismatch)])
    }

    @Test func smallRateDeviationIsTolerated() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        #expect(Self.run(&monitor, [Self.tick(measured: 47_500), Self.tick(measured: 49_000)]).isEmpty)
    }

    @Test func noBuffersAfterSomeZerosIsReportedAsZeros() {
        var monitor = CaptureHealthMonitor(tuning: .remote)
        let verdicts = Self.run(&monitor, [Self.zeros, Self.noBuffers, Self.noBuffers])
        #expect(verdicts.map(\.1) == [.rebuild(.allZeroBuffers)])
    }
}

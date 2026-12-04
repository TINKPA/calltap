@testable import AudioCapture
import CallTapCore
import Foundation
import os
import Testing

/// A source that produces a 440 Hz tone into its ring from a timer, as a
/// device would, so the recorder's queue logic runs without audio hardware.
final class FakeSource: CaptureSource, @unchecked Sendable {
    struct State {
        var opens = 0
        var active = true
        /// Opens after which the stream stays silent-dead (no chunks).
        var deadOpens: Set<Int> = []
        /// Device name per open (1-based); "Fake Mic" when absent.
        var names: [Int: String] = [:]
        /// The next `pendingChange` poll reports a better input device once.
        var deviceSwitchPending = false
    }

    let rate: Double
    let channels: Int
    let state = OSAllocatedUnfairLock(initialState: State())
    private var producer: DispatchSourceTimer?

    init(rate: Double = 16_000, channels: Int = 1) {
        self.rate = rate
        self.channels = channels
    }

    private var announce: (@Sendable (String) -> Void)?

    var deviceName: String? { state.withLock { $0.names[$0.opens] ?? "Fake Mic" } }
    var opens: Int { state.withLock { $0.opens } }

    static func factory(_ source: FakeSource) -> RecorderCore.SourceFactory {
        { _, _, used in
            source.announce = used
            return source
        }
    }

    func open() throws -> CaptureStream? {
        close()
        let (open, dead) = state.withLock { s -> (Int, Bool) in
            s.opens += 1
            return (s.opens, s.deadOpens.contains(s.opens))
        }
        if let name = deviceName { announce?(name) }
        let stream = CaptureStream(sampleRate: rate, channels: channels)
        guard !dead else { return stream }
        let frames = Int(rate / 100)
        let channels = channels
        let step = 2 * Double.pi * 440 / rate
        let ring = stream.ring
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "fake.io.\(open)"))
        nonisolated(unsafe) var phase = 0.0
        nonisolated(unsafe) var buffer = [Float](repeating: 0, count: frames * channels)
        timer.schedule(deadline: .now(), repeating: 0.01)
        timer.setEventHandler {
            for f in 0..<frames {
                let v = Float(sin(phase)) * 0.5
                for c in 0..<channels { buffer[f * channels + c] = v }
                phase += step
            }
            let host = HostTime.now - HostTime.ticks(forSeconds: Double(frames) / self.rate)
            ring.write(interleaved: buffer, frames: frames, hostTime: host)
        }
        timer.resume()
        producer = timer
        return stream
    }

    func close() {
        producer?.cancel()
        producer = nil
    }

    func isTargetActive() -> Bool { state.withLock { $0.active } }
    func pendingChange() -> RebuildReason? {
        state.withLock { s in
            defer { s.deviceSwitchPending = false }
            return s.deviceSwitchPending ? .inputDeviceChanged : nil
        }
    }
    func stopWatching() {}
}

@Suite(.serialized) struct TrackRecorderTests {
    static var fastTuning: CaptureHealthMonitor.Tuning {
        var tuning = CaptureHealthMonitor.Tuning()
        tuning.stallSeconds = 1
        tuning.suspectSeconds = 3
        return tuning
    }

    func makeRecorder(_ source: FakeSource, name: String = "track.caf", t0: UInt64 = HostTime.now,
                      tuning: CaptureHealthMonitor.Tuning = fastTuning) throws -> (TrackRecorder, URL) {
        let url = try temporaryDirectory().appendingPathComponent(name)
        let recorder = try TrackRecorder.make(kind: .microphone, url: url, t0: t0, tuning: tuning,
                                              fallback: (48_000, 1), source: FakeSource.factory(source))
        return (recorder, url)
    }

    /// Collects health events in the background.
    final class HealthLog: @unchecked Sendable {
        private let events = OSAllocatedUnfairLock<[TrackHealth]>(initialState: [])
        init(_ stream: AsyncStream<TrackHealth>) {
            Task { for await event in stream { self.events.withLock { $0.append(event) } } }
        }
        var all: [TrackHealth] { events.withLock { $0 } }
        func waitFor(_ predicate: @escaping ([TrackHealth]) -> Bool, timeout: Double) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate(all) { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return predicate(all)
        }
    }

    @Test func recordsAndPadsToTheStopTime() async throws {
        let source = FakeSource()
        let t0 = HostTime.now
        let (recorder, url) = try makeRecorder(source, t0: t0)
        #expect(recorder.inputDeviceName == "Fake Mic")
        #expect(recorder.fileFormat.sampleRate == 16_000)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let stop = t0 + ticks(2)   // a little in the future: the rest is padding
        let stats = recorder.stop(at: stop)
        #expect(stats.duration == 2)
        #expect(stats.peakDB > -7 && stats.peakDB < -5)
        #expect(stats.inputDevices == ["Fake Mic"])
        #expect(stats.filledSilenceSeconds > 0.5)
        let (_, frames, samples) = try readFile(url)
        #expect(frames == 32_000)
        #expect(samples[8000...12000].contains { $0 != 0 })
        // Idempotent.
        #expect(recorder.stop(at: stop + ticks(5)) == stats)
    }

    @Test func twoTracksStoppedTogetherHaveTheSameDuration() async throws {
        let t0 = HostTime.now
        let (a, _) = try makeRecorder(FakeSource(rate: 16_000, channels: 1), name: "a.caf", t0: t0)
        let (b, _) = try makeRecorder(FakeSource(rate: 48_000, channels: 2), name: "b.caf", t0: t0)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let stop = HostTime.now
        let sa = a.stop(at: stop)
        let sb = b.stop(at: stop)
        // Same stop frame in each file's own rate: equal to within one frame
        // of the slower file (rounding to whole frames).
        #expect(abs(sa.duration - sb.duration) < 1.0 / 16_000)
        #expect(abs(sa.duration - HostTime.seconds(from: t0, to: stop)) < 0.001)
    }

    @Test func levelsArriveOncePerSecond() async throws {
        let (recorder, _) = try makeRecorder(FakeSource())
        var iterator = recorder.levels.makeAsyncIterator()
        let first = await iterator.next()
        let level = try #require(first)
        #expect(level > -7 && level < -5)
        _ = recorder.stop(at: HostTime.now)
    }

    @Test func eventsAreDebouncedIntoOneRebuild() async throws {
        let source = FakeSource()
        let (recorder, _) = try makeRecorder(source)
        let log = HealthLog(recorder.health)
        for _ in 0..<4 { recorder.requestRebuild(.defaultOutputChanged) }
        #expect(await log.waitFor({ $0.contains(.rebuilt(reason: .defaultOutputChanged)) }, timeout: 3))
        try await Task.sleep(nanoseconds: 700_000_000)
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuilds == 1)
        #expect(stats.rebuildReasons == [.defaultOutputChanged])
        #expect(source.opens == 2)
    }

    @Test func micDeviceSwitchIsReportedAndEveryDeviceListed() async throws {
        let source = FakeSource()
        source.state.withLock { $0.names = [2: "Headset Mic"] }
        let (recorder, _) = try makeRecorder(source)
        let log = HealthLog(recorder.health)
        source.state.withLock { $0.deviceSwitchPending = true }
        // The better-device poll waits out the cooldown after the first open.
        #expect(await log.waitFor({ $0.contains(.rebuilt(reason: .inputDeviceChanged)) },
                                  timeout: RecorderCore.deviceSwitchCooldown + 3))
        #expect(recorder.inputDeviceName == "Headset Mic")
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuildReasons == [.inputDeviceChanged])
        #expect(stats.inputDevices == ["Fake Mic", "Headset Mic"])
    }

    #if DEBUG
    @Test func simulatedStallRebuildsWithNoBuffers() async throws {
        let source = FakeSource()
        let (recorder, _) = try makeRecorder(source)
        let log = HealthLog(recorder.health)
        try await Task.sleep(nanoseconds: 300_000_000)
        recorder.simulateStall()
        #expect(await log.waitFor({ $0.contains(.rebuilt(reason: .noBuffers)) }, timeout: 4))
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuildReasons.first == .noBuffers)
        #expect(source.opens >= 2)
        #expect(stats.filledSilenceSeconds > 0.5)
    }

    @Test func simulatedZerosEndInPermissionSuspicion() async throws {
        let (recorder, _) = try makeRecorder(FakeSource())
        let log = HealthLog(recorder.health)
        recorder.simulateZeros()
        #expect(await log.waitFor({ $0.contains(.suspectNoPermission) }, timeout: 7))
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuildReasons.contains(.allZeroBuffers))
        #expect(log.all.first == .ok)
    }
    #endif

    @Test func silentRestartIsRetriedByTheHeartbeat() async throws {
        let source = FakeSource()
        source.state.withLock { $0.deadOpens = [2, 3] }
        var patient = Self.fastTuning
        patient.stallSeconds = 30   // only the heartbeat may act here
        let (recorder, _) = try makeRecorder(source, tuning: patient)
        recorder.requestRebuild(.sampleRateChanged)
        // Open 2 (dead) at 0.5 s, retry 3 (dead) at 1.7 s, retry 4 (alive) at 2.9 s.
        try await Task.sleep(nanoseconds: 3_600_000_000)
        let stats = recorder.stop(at: HostTime.now)
        #expect(source.opens == 4)
        #expect(stats.rebuilds == 1)
    }

    @Test func idleTargetIsNotRebuilt() async throws {
        let source = FakeSource()
        source.state.withLock { $0.active = false; $0.deadOpens = [] }
        let (recorder, _) = try makeRecorder(source)
        #if DEBUG
        recorder.simulateStall()
        #endif
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuilds == 0)
    }
}

@testable import AudioCapture
import AVFoundation
import CallTapCore
import Foundation
import Testing

/// Real devices, real taps. Off by default (CI has no audio hardware and no
/// System Audio permission); run locally with `CALLTAP_LIVE_TESTS=1 swift test`.
/// Exact zeros from the tap mean the process running the tests lacks the
/// System Audio Recording permission, not a capture bug.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CALLTAP_LIVE_TESTS"] == "1"))
struct LiveCaptureTests {
    @Test func tapRecordsAnotherProcessPlayingATone() async throws {
        let directory = try temporaryDirectory()
        let tone = directory.appendingPathComponent("tone.caf")
        try writeTone(to: tone, seconds: 4)
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = ["-v", "0.05", tone.path]   // quiet: this plays on the speakers
        try player.run()
        defer { player.terminate() }

        let pid = player.processIdentifier
        var object: AudioObjectID?
        for _ in 0..<40 where object == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            object = AudioObject.processObject(forPID: pid)
        }
        let target = try #require(object, "afplay never got an audio process object")
        let targets = TapTargets(objectIDs: [target], bundleIDs: []) {
            AudioObject.processObject(forPID: pid).map { [$0] } ?? []
        }

        let t0 = HostTime.now
        let url = directory.appendingPathComponent("remote.caf")
        let recorder = try TrackRecorder.remote(targets: targets, url: url, t0: t0)
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let stats = recorder.stop(at: t0 + ticks(2))
        let (format, frames, _) = try readFile(url)
        print("live remote: \(format.sampleRate) Hz \(format.channelCount) ch, \(frames) frames, peak \(stats.peakDB) dBFS, rebuilds \(stats.rebuildReasons)")
        #expect(stats.duration == 2)
        #expect(stats.peakDB > -120, "only exact zeros: this process probably lacks System Audio Recording permission")
    }

    /// Stop after a rebuild must leave no aggregate device and no process tap
    /// behind in this process (both are private, so only we can see them).
    @Test func stopAfterRebuildLeavesNoCoreAudioObjects() async throws {
        let directory = try temporaryDirectory()
        let tone = directory.appendingPathComponent("tone.caf")
        try writeTone(to: tone, seconds: 6)
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = ["-v", "0.02", tone.path]
        try player.run()
        defer { player.terminate() }
        let pid = player.processIdentifier
        var object: AudioObjectID?
        for _ in 0..<40 where object == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            object = AudioObject.processObject(forPID: pid)
        }
        let target = try #require(object)
        let targets = TapTargets(objectIDs: [target], bundleIDs: []) {
            AudioObject.processObject(forPID: pid).map { [$0] } ?? []
        }
        let before = ourObjects()
        let t0 = HostTime.now
        let recorder = try TrackRecorder.remote(targets: targets, url: directory.appendingPathComponent("remote.caf"), t0: t0)
        #expect(ourObjects().aggregates == before.aggregates + 1)
        recorder.requestRebuild(.defaultOutputChanged)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        #expect(ourObjects().aggregates == before.aggregates + 1, "a rebuild must replace, not add, the aggregate")
        let stats = recorder.stop(at: HostTime.now)
        #expect(stats.rebuilds == 1)
        // The HAL drops destroyed objects from its lists asynchronously.
        var after = ourObjects()
        for _ in 0..<40 where after != before {
            try await Task.sleep(nanoseconds: 50_000_000)
            after = ourObjects()
        }
        #expect(after.aggregates == before.aggregates)
        #expect(after.taps == before.taps)
    }

    /// Aggregate devices whose UID is ours, and process taps, visible to this process.
    private func ourObjects() -> (aggregates: Int, taps: Int) {
        let prefix = "\(CallTapIdentity.bundleIDPrefix).aggregate."
        let aggregates = AudioObject.objects(AudioObject.system, kAudioHardwarePropertyDevices).filter {
            AudioObject.string($0, kAudioDevicePropertyDeviceUID)?.hasPrefix(prefix) == true
        }
        let taps = AudioObject.objects(AudioObject.system, kAudioHardwarePropertyTapList)
        return (aggregates.count, taps.count)
    }

    @Test func microphoneRecordsFromASafeDevice() async throws {
        let url = try temporaryDirectory().appendingPathComponent("mic.caf")
        let t0 = HostTime.now
        let recorder = try TrackRecorder.microphone(url: url, t0: t0)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let stats = recorder.stop(at: t0 + ticks(1.5))
        print("live mic: devices \(stats.inputDevices), peak \(stats.peakDB) dBFS, filled \(stats.filledSilenceSeconds) s")
        #expect(stats.duration == 1.5)
    }

    @Test func permissionSelfTestAndPreflight() async {
        let preflight = SystemAudioPermission.preflight()
        let result = await SystemAudioPermission.selfTest()
        print("live permission: preflight \(preflight), self-test \(result)")
        if case .failed(let message) = result {
            Issue.record("self-test failed: \(message)")
        }
    }

    private func writeTone(to url: URL, seconds: Double) throws {
        let rate = 48_000.0
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            buffer.floatChannelData![0][i] = Float(sin(2 * Double.pi * 440 * Double(i) / rate)) * 0.5
        }
        try file.write(from: buffer)
    }
}

import AVFoundation
import CallTapCore
import Foundation
@testable import Library
import Testing

@Suite struct CompressorTests {
    /// A session with two settled CAF tracks: remote stereo, mic as a 4-channel array.
    private func session(_ box: Sandbox, seconds: Double = 3, micChannels: AVAudioChannelCount = 4,
                         remoteRate: Double = 48_000, micRate: Double = 48_000)
        async throws -> (SessionStore, SessionFolder) {
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        let remote = folder.url.appendingPathComponent("remote.caf")
        let mic = folder.url.appendingPathComponent("mic.caf")
        try AudioFixture.write(remote, seconds: seconds, sampleRate: remoteRate, channels: 2)
        try AudioFixture.write(mic, seconds: seconds, sampleRate: micRate, channels: micChannels)
        try AudioFixture.setModified(remote, oneHourAgo)
        try AudioFixture.setModified(mic, oneHourAgo)
        try await store.update(folder.id) { m in
            m.tracks = [TrackEntry(name: .remote, file: "remote.caf", duration: seconds, peakDB: -12),
                        TrackEntry(name: .mic, file: "mic.caf", duration: seconds, peakDB: -12, inputDevice: "Array")]
        }
        return (store, folder)
    }

    @Test func durationTolerance() {
        #expect(Compressor.durationsMatch(3600, 3600.4))
        #expect(Compressor.durationsMatch(3600, 3603))      // 0.1 % of an hour is 3.6 s
        #expect(!Compressor.durationsMatch(3600, 3604))
        #expect(!Compressor.durationsMatch(60, 61))
        #expect(Compressor.durationsMatch(1, 1.5))           // 0.5 s floor
    }

    @Test func compressesBothTracksAndTrashesTheCAFs() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        #expect(try AudioFixture.format(of: folder.url.appendingPathComponent("mic.caf")).channelCount == 4)
        let progress = Recorder<Double>()
        let result = try await Compressor.compressSession(folder.id, in: store) { progress.add($0) }

        #expect(Set(result.compressed) == [.remote, .mic])
        #expect(result.failed.isEmpty)
        #expect(result.bytesSaved > 0)
        let m = try await store.manifest(for: folder.id)
        let remote = try #require(m.tracks.first { $0.name == .remote })
        let mic = try #require(m.tracks.first { $0.name == .mic })
        #expect(remote.file == "remote.m4a" && remote.codec == .aac)
        #expect(mic.file == "mic.m4a" && mic.codec == .aac)
        #expect(abs(remote.duration - 3) < 0.01 && abs(mic.duration - 3) < 0.01)
        #expect(mic.inputDevice == "Array", "other fields survive")

        #expect(try AudioFixture.format(of: folder.url.appendingPathComponent("remote.m4a")).channelCount == 2)
        #expect(try AudioFixture.format(of: folder.url.appendingPathComponent("mic.m4a")).channelCount == 1)
        #expect(box.trashed() == ["mic.caf", "remote.caf"], "CAFs are trashed, not deleted")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
        #expect(left == ["mic.m4a", "remote.m4a", SessionStore.manifestName])

        let values = progress.values
        #expect(values.last == 1)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "progress never goes back")
    }

    @Test func refusesOnDurationMismatchAndKeepsTheCAF() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        let result = try await Compressor.compressSession(folder.id, in: store, now: Date(),
                                                          settle: Compressor.settleSeconds,
                                                          verify: { _, _ in false }, progress: nil)
        #expect(result.compressed.isEmpty)
        guard case .durationMismatch = result.failed[.remote] else {
            Issue.record("expected a duration mismatch, got \(String(describing: result.failed[.remote]))")
            return
        }
        let m = try await store.manifest(for: folder.id)
        #expect(m.tracks.allSatisfy { $0.codec == .caf })
        #expect(m.tracks.allSatisfy { $0.compressionError?.hasPrefix("duration mismatch") == true })
        #expect(m.detection.healthFlags.isEmpty, "refusals live on the track, not in the health flags")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
        #expect(left == ["mic.caf", "remote.caf", SessionStore.manifestName], "no m4a, no temp file")
        #expect(box.trashed() == [".mic.encoding.m4a", ".remote.encoding.m4a"], "rejected encodes are trashed")

        // A later successful run clears the errors, and flags an older build wrote.
        try await store.update(folder.id) { $0.detection.healthFlags = ["compressionFailed.remote", "interrupted"] }
        _ = try await Compressor.compressSession(folder.id, in: store)
        let after = try await store.manifest(for: folder.id)
        #expect(after.tracks.allSatisfy { $0.compressionError == nil })
        #expect(after.detection.healthFlags == ["interrupted"])
        #expect(after.tracks.allSatisfy { $0.codec == .aac })
    }

    @Test func waitsForTheSettleTime() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        try AudioFixture.setModified(folder.url.appendingPathComponent("mic.caf"), Date().addingTimeInterval(-30))
        await #expect(throws: Compressor.Failure.self) {
            _ = try await Compressor.compressSession(folder.id, in: store)
        }
        #expect(box.trashed().isEmpty)
        #expect(try await store.manifest(for: folder.id).tracks.allSatisfy { $0.codec == .caf },
                "nothing changes before every track has settled")
    }

    @Test func skipsHeaderOnlyCAFs() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        let remote = folder.url.appendingPathComponent("remote.caf")
        try AudioFixture.writeHeaderOnly(remote)
        try AudioFixture.setModified(remote, oneHourAgo)
        let result = try await Compressor.compressSession(folder.id, in: store)
        #expect(result.skipped == [.remote])
        #expect(result.compressed == [.mic])
        #expect(FileManager.default.fileExists(atPath: remote.path))
        let track = try await store.manifest(for: folder.id).tracks.first { $0.name == .remote }
        #expect(track?.codec == .caf)
    }

    @Test func resamplesAbove48kAndClampsBitRateForNarrowbandMics() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box, seconds: 2, micChannels: 1, remoteRate: 96_000, micRate: 16_000)
        let result = try await Compressor.compressSession(folder.id, in: store)
        #expect(result.failed.isEmpty, "\(result.failed)")
        let remote = try AudioFixture.format(of: folder.url.appendingPathComponent("remote.m4a"))
        let mic = try AudioFixture.format(of: folder.url.appendingPathComponent("mic.m4a"))
        #expect(remote.sampleRate == 48_000)
        #expect(mic.sampleRate == 16_000)
        let tracks = try await store.manifest(for: folder.id).tracks
        #expect(tracks.allSatisfy { abs($0.duration - 2) < 0.05 })
    }

    @Test func planFollowsTheSpec() throws {
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let quad = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)
            .map { AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: $0) })
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        #expect(AACEncoder.plan(for: .remote, source: stereo) == .init(channels: 2, sampleRate: 48_000, bitRate: 96_000))
        #expect(AACEncoder.plan(for: .mic, source: quad) == .init(channels: 1, sampleRate: 48_000, bitRate: 64_000))
        #expect(AACEncoder.plan(for: .remote, source: mono) == .init(channels: 1, sampleRate: 48_000, bitRate: 64_000))
        #expect(AACEncoder.supportedBitRate(near: 64_000, sampleRate: 16_000, channels: 1) <= 48_000)
    }

    @Test func mixdownAveragesChannels() throws {
        let quad = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)
            .map { AVAudioFormat(standardFormatWithSampleRate: 48_000, channelLayout: $0) })
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let src = try #require(AVAudioPCMBuffer(pcmFormat: quad, frameCapacity: 4))
        let dst = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 4))
        src.frameLength = 4
        for c in 0..<4 { for i in 0..<4 { src.floatChannelData![c][i] = Float(c) } }
        AACEncoder.mix(src, into: dst)
        #expect(dst.frameLength == 4)
        #expect((0..<4).allSatisfy { dst.floatChannelData![0][$0] == 1.5 })
    }

    @Test func repairsAManifestStillNamingAReplacedCAF() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        // Crash after the m4a replaced the CAF but before the manifest was updated.
        let remoteCAF = folder.url.appendingPathComponent("remote.caf")
        try AudioFixture.write(folder.url.appendingPathComponent("remote.m4a"), seconds: 3, channels: 2)
        try box.trasher.trash(remoteCAF)
        let result = try await Compressor.compressSession(folder.id, in: store)
        #expect(Set(result.compressed) == [.remote, .mic])
        let remote = try await store.manifest(for: folder.id).tracks.first { $0.name == .remote }
        #expect(remote?.file == "remote.m4a")
        #expect(remote?.codec == .aac)
    }

    @Test func trashesALeftoverCAFOnlyWhenItMatches() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box)
        _ = try await Compressor.compressSession(folder.id, in: store)
        // Crash after the manifest update but before the CAF was trashed.
        let caf = folder.url.appendingPathComponent("remote.caf")
        try AudioFixture.write(caf, seconds: 3, channels: 2)
        let mic = folder.url.appendingPathComponent("mic.caf")
        try AudioFixture.write(mic, seconds: 10, channels: 1)     // does not match: must stay
        _ = try await Compressor.compressSession(folder.id, in: store)
        #expect(!FileManager.default.fileExists(atPath: caf.path))
        #expect(FileManager.default.fileExists(atPath: mic.path))
    }

    @Test func cancellationLeavesTheCAF() async throws {
        let box = try Sandbox()
        let (store, folder) = try await session(box, seconds: 30)
        let task = Task { try await Compressor.compressSession(folder.id, in: store) }
        task.cancel()
        _ = try? await task.value
        let m = try await store.manifest(for: folder.id)
        for track in m.tracks {
            let file = folder.url.appendingPathComponent(track.file)
            #expect(FileManager.default.fileExists(atPath: file.path), "\(track.file) must exist")
        }
        let hidden = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.hasPrefix(".") }
        #expect(hidden.isEmpty, "no temp file left behind")
    }
}

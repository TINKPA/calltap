@testable import AudioCapture
import Foundation
import Testing

@Suite struct AlignedWriterTests {
    let t0: UInt64 = 1_000_000_000

    @Test func frameIndexFollowsHostTime() {
        let writer = AlignedWriter(sampleRate: 48_000, channels: 2, t0: t0)
        #expect(writer.frameIndex(forHostTime: t0) == 0)
        #expect(writer.frameIndex(forHostTime: t0 + ticks(1)) == 48_000)
        #expect(writer.frameIndex(forHostTime: t0 - ticks(0.5)) == -24_000)
    }

    @Test func contiguousChunksAreAppended() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        for i in 0..<10 {
            let p = writer.place(frames: 100, hostTime: t0 + ticks(Double(i) * 0.1))
            #expect(p == .init(silence: 0, skip: 0, write: 100))
        }
        #expect(writer.framesWritten == 1000)
        #expect(writer.filledSilenceFrames == 0)
    }

    @Test func jitterWithinToleranceNeverInsertsOrTrims() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        let jitter = [0.0, 0.03, -0.04, 0.09, -0.09, 0.0, 0.05, -0.02]
        for (i, offset) in jitter.enumerated() {
            let p = writer.place(frames: 100, hostTime: t0 + ticks(max(0, Double(i) * 0.1 + offset)))
            #expect(p.silence == 0 && p.skip == 0 && p.write == 100)
        }
        #expect(writer.framesWritten == 800)
    }

    @Test func gapIsFilledWithSilence() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = writer.place(frames: 100, hostTime: t0)
        // The app sent nothing for 2.9 s (the 11-24 Zoom call's missing half).
        let p = writer.place(frames: 100, hostTime: t0 + ticks(3))
        #expect(p == .init(silence: 2900, skip: 0, write: 100))
        #expect(writer.framesWritten == 3100)
        #expect(writer.filledSilenceSeconds == 2.9)
    }

    @Test func firstChunkLateStartsWithSilence() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        let p = writer.place(frames: 50, hostTime: t0 + ticks(1.5))
        #expect(p.silence == 1500)
    }

    @Test func overlapBeyondToleranceIsTrimmed() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = writer.place(frames: 1000, hostTime: t0)
        // A chunk stamped 0.5 s back overlaps 500 frames already written.
        let p = writer.place(frames: 800, hostTime: t0 + ticks(0.5))
        #expect(p == .init(silence: 0, skip: 500, write: 300))
        #expect(writer.framesWritten == 1300)
        #expect(writer.discardedFrames == 500)
    }

    @Test func chunkEntirelyInThePastIsDropped() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = writer.place(frames: 2000, hostTime: t0)
        let p = writer.place(frames: 100, hostTime: t0 + ticks(0.2))
        #expect(p.write == 0)
        #expect(writer.framesWritten == 2000)
    }

    @Test func audioBeforeT0IsTrimmed() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        let p = writer.place(frames: 400, hostTime: t0 - ticks(0.3))
        #expect(p == .init(silence: 0, skip: 300, write: 100))
    }

    @Test func driftIsCorrectedWithoutAccumulating() {
        // A device 0.5 % fast: the file never drifts more than the tolerance
        // from wall clock, however long the call.
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        var host = 0.0
        for _ in 0..<3600 {
            _ = writer.place(frames: 1005, hostTime: t0 + ticks(host))
            host += 1
            let ideal = writer.frameIndex(forHostTime: t0 + ticks(host))
            #expect(abs(writer.framesWritten - ideal) <= 100 + 1005)
        }
        #expect(abs(writer.framesWritten - 3_600_000) <= 1105)
    }

    @Test func stopClipsLateAudioAndPads() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = writer.place(frames: 900, hostTime: t0)
        writer.end(at: t0 + ticks(1))
        let p = writer.place(frames: 300, hostTime: t0 + ticks(0.9))
        #expect(p.write == 100)
        #expect(writer.finish() == 0)
        #expect(writer.framesWritten == 1000)

        var short = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = short.place(frames: 200, hostTime: t0)
        short.end(at: t0 + ticks(1))
        #expect(short.finish() == 800)
        #expect(short.framesWritten == 1000)
    }

    @Test func stopClipsSilenceToo() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        writer.end(at: t0 + ticks(1))
        let p = writer.place(frames: 100, hostTime: t0 + ticks(2))
        #expect(p == .init(silence: 1000, skip: 0, write: 0))
        #expect(writer.finish() == 0)
    }

    @Test func finishWithoutEndIsNoOp() {
        var writer = AlignedWriter(sampleRate: 1000, channels: 1, t0: t0)
        _ = writer.place(frames: 10, hostTime: t0)
        #expect(writer.finish() == 0)
    }

    /// The prototype's incident: remote gaps and jitter, mic steady, different
    /// rates. Stopped at the same host time, both last exactly as long.
    @Test func bothTracksEndOnTheSameFrame() {
        var remote = AlignedWriter(sampleRate: 48_000, channels: 2, t0: t0)
        var mic = AlignedWriter(sampleRate: 44_100, channels: 1, t0: t0)
        var generator = SystemRandomNumberGenerator()
        var host = 0.0
        while host < 60 {
            // Remote: 512-frame buffers with ±5 ms jitter, silent from 10 s to 40 s.
            if !(10..<40).contains(host) {
                let jitter = Double.random(in: -0.005...0.005, using: &generator)
                _ = remote.place(frames: 512, hostTime: t0 + ticks(max(0, host + jitter)))
            }
            host += 512 / 48_000
        }
        host = 0
        while host < 59.7 {
            _ = mic.place(frames: 441, hostTime: t0 + ticks(host))
            host += 0.01
        }
        let stop = t0 + ticks(60.25)
        remote.end(at: stop)
        mic.end(at: stop)
        _ = remote.finish()
        _ = mic.finish()
        #expect(remote.duration == mic.duration)
        #expect(remote.framesWritten == remote.frameIndex(forHostTime: stop))
        #expect(mic.framesWritten == mic.frameIndex(forHostTime: stop))
        #expect(remote.filledSilenceSeconds > 29)
    }
}

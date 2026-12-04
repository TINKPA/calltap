@testable import AudioCapture
import AVFoundation
import Testing

@Suite struct TrackFileTests {
    let t0: UInt64 = 10_000_000

    @Test func writesAlignedAudioWithSilenceAndPadding() throws {
        let url = try temporaryDirectory().appendingPathComponent("remote.caf")
        let file = try TrackFile(url: url, sampleRate: 8000, channels: 2, t0: t0)
        let chunk = constantFrames(800, channels: 2, value: 0.5)
        file.append(chunk, frames: 800, hostTime: t0, sourceRate: 8000, sourceChannels: 2)
        // 0.4 s of nothing, then another 0.1 s chunk.
        file.append(chunk, frames: 800, hostTime: t0 + ticks(0.5), sourceRate: 8000, sourceChannels: 2)
        file.end(at: t0 + ticks(1))
        file.finish()

        let (format, frames, samples) = try readFile(url)
        #expect(format.sampleRate == 8000)
        #expect(format.channelCount == 2)
        #expect(frames == 8000)
        #expect(samples[0] == 0.5)
        #expect(samples[2 * 1000] == 0)          // inside the gap
        #expect(samples[2 * 4000] == 0.5)        // second chunk at 0.5 s
        #expect(samples[2 * 4800] == 0)          // padding after it
        #expect(file.aligned.filledSilenceFrames == 3200 + 3200)
    }

    @Test func largeChunksAreWrittenInBlocks() throws {
        let url = try temporaryDirectory().appendingPathComponent("big.caf")
        let file = try TrackFile(url: url, sampleRate: 48_000, channels: 1, t0: t0)
        let frames = 20_000
        let ramp = (0..<frames).map { Float($0) / Float(frames) }
        file.append(ramp, frames: frames, hostTime: t0, sourceRate: 48_000, sourceChannels: 1)
        file.end(at: t0 + ticks(Double(frames) / 48_000))
        file.finish()
        let (_, written, samples) = try readFile(url)
        #expect(written == frames)
        let firstMismatch = zip(samples, ramp).enumerated().first { $0.element.0 != $0.element.1 }
        #expect(firstMismatch == nil, "\(String(describing: firstMismatch)) count \(samples.count)")
    }

    /// After a rebuild the source may run at another rate (or channel count);
    /// the file keeps its format and the audio keeps its duration.
    @Test func laterSourceInAnotherFormatIsConverted() throws {
        let url = try temporaryDirectory().appendingPathComponent("mic.caf")
        let file = try TrackFile(url: url, sampleRate: 48_000, channels: 1, t0: t0)
        let rate = 16_000.0
        let chunkFrames = 160
        var phase = 0.0
        for i in 0..<100 {
            var samples = [Float](repeating: 0, count: chunkFrames * 2)
            for f in 0..<chunkFrames {
                let value = Float(sin(phase)) * 0.5
                samples[2 * f] = value
                samples[2 * f + 1] = value
                phase += 2 * .pi * 440 / rate
            }
            file.append(samples, frames: chunkFrames, hostTime: t0 + ticks(Double(i) * 0.01),
                        sourceRate: rate, sourceChannels: 2)
        }
        file.end(at: t0 + ticks(1))
        file.finish()
        let (format, frames, samples) = try readFile(url)
        #expect(format.sampleRate == 48_000)
        #expect(format.channelCount == 1)
        #expect(frames == 48_000)
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.3 && peak < 1.0)
    }
}

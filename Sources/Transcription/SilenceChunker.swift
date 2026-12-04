@preconcurrency import AVFAudio
import Accelerate
import CallTapCore
import Foundation

/// Plans ≤ 55 s pieces of a long file for `SFSpeechRecognizer`, cut at the
/// quietest moment so no word is split (a single request on a long file
/// returned only the last utterance, Phase 1 R1.3).
enum SilenceChunker {
    /// Length of one loudness window.
    static let windowSeconds: Double = 0.1
    /// Cuts are searched in the last part of each piece, so pieces stay long
    /// enough to give the recogniser context.
    static let minChunkSeconds: Double = 20

    /// Pieces as start…end seconds, covering `duration` without gaps.
    /// `levels` holds one mean-square loudness value per `window` seconds.
    static func plan(levels: [Float], window: Double = windowSeconds, duration: Double,
                     maxChunk: Double, minChunk: Double = minChunkSeconds) -> [ClosedRange<Double>] {
        guard duration > 0 else { return [] }
        var pieces: [ClosedRange<Double>] = []
        var start = 0.0
        while duration - start > maxChunk {
            let first = Int(((start + minChunk) / window).rounded(.up))
            let last = min(levels.count - 1, Int(((start + maxChunk) / window).rounded(.down)) - 1)
            let cut: Double
            if first <= last {
                // Smooth over ±1 window so a single quiet frame mid-word does not win;
                // on ties the later window wins, keeping pieces long.
                let quietest = (first...last).min { a, b in
                    let la = smoothed(levels, a), lb = smoothed(levels, b)
                    return la != lb ? la < lb : a > b
                }!
                cut = (Double(quietest) + 0.5) * window
            } else {
                cut = start + maxChunk
            }
            pieces.append(start...cut)
            start = cut
        }
        pieces.append(start...duration)
        return pieces
    }

    private static func smoothed(_ levels: [Float], _ i: Int) -> Float {
        let lo = max(0, i - 1), hi = min(levels.count - 1, i + 1)
        return levels[lo...hi].reduce(0, +) / Float(hi - lo + 1)
    }

    /// Mean-square loudness per window over all channels, read in windows so
    /// an hour-long recording never sits in memory.
    static func levels(of file: AVAudioFile, window: Double = windowSeconds) throws -> [Float] {
        let frames = AVAudioFrameCount(max(1, (file.processingFormat.sampleRate * window).rounded()))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw TranscriptionError.unreadableAudio("unsupported audio format")
        }
        file.framePosition = 0
        var levels: [Float] = []
        levels.reserveCapacity(Int(file.length / AVAudioFramePosition(frames)) + 1)
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            var total: Float = 0
            for c in 0..<Int(buffer.format.channelCount) {
                var meanSquare: Float = 0
                vDSP_measqv(channels[c], 1, &meanSquare, vDSP_Length(buffer.frameLength))
                total += meanSquare
            }
            levels.append(total / Float(buffer.format.channelCount))
        }
        return levels
    }

    /// The frames of `range` mixed down to one channel, the format the
    /// recogniser handles most reliably.
    static func monoBuffer(of file: AVAudioFile, range: ClosedRange<Double>) throws -> AVAudioPCMBuffer? {
        let rate = file.processingFormat.sampleRate
        let first = AVAudioFramePosition(range.lowerBound * rate)
        let count = AVAudioFrameCount(min(file.length, AVAudioFramePosition(range.upperBound * rate)) - first)
        guard count > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count),
              let monoFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: count) else { return nil }
        file.framePosition = first
        try file.read(into: source, frameCount: count)
        guard let input = source.floatChannelData, let output = mono.floatChannelData?[0] else { return nil }
        let channels = Int(source.format.channelCount)
        let length = vDSP_Length(source.frameLength)
        var scale = 1 / Float(channels)
        vDSP_vsmul(input[0], 1, &scale, output, 1, length)
        for c in 1..<max(1, channels) {
            vDSP_vsma(input[c], 1, &scale, output, 1, output, 1, length)
        }
        mono.frameLength = source.frameLength
        return mono
    }
}

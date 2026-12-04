import Accelerate
import AudioToolbox
import AVFoundation
import CallTapCore
import Foundation
import os

/// Blocking audio-file work (decode, encode, measure). Everything here runs
/// on `AudioWork.queue`, never on the Swift concurrency pool, because one hour
/// of audio keeps a thread busy for many seconds.
enum AudioWork {
    private static let queue = DispatchQueue(label: CallTapIdentityLabel.encoder, qos: .utility,
                                             attributes: .concurrent)

    /// Runs `work` on the audio queue. Task cancellation sets the flag `work` polls.
    static func run<T: Sendable>(_ work: @escaping @Sendable (_ isCancelled: @Sendable () -> Bool) throws -> T)
        async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let isCancelled: @Sendable () -> Bool = { cancelled.withLock { $0 } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { continuation.resume(with: Result { try work(isCancelled) }) }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Frames per read/write while streaming a file.
    static let chunkFrames: AVAudioFrameCount = 32_768

    /// Playable length in seconds, from the file's frame count (AAC priming excluded).
    static func duration(of url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let rate = file.fileFormat.sampleRate
        return rate > 0 ? Double(file.length) / rate : 0
    }

    /// Peak level over all channels in dBFS; -120 for digital silence or an empty file.
    static func peakDB(of url: URL, isCancelled: () -> Bool = { false }) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames)
        else { throw Compressor.Failure.unreadable("cannot allocate a read buffer") }
        var peak: Float = 0
        while file.framePosition < file.length {
            if isCancelled() { throw CancellationError() }
            try file.read(into: buffer, frameCount: chunkFrames)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for c in 0..<Int(buffer.format.channelCount) {
                var m: Float = 0
                vDSP_maxmgv(channels[c], 1, &m, vDSP_Length(buffer.frameLength))
                peak = max(peak, m)
            }
        }
        return peak > 0 ? max(-120, 20 * log10(Double(peak))) : -120
    }
}

/// Encodes one PCM track to AAC in an .m4a container with AVAudioFile.
struct AACEncoder {
    /// Output shape for one track.
    struct Plan: Equatable {
        var channels: AVAudioChannelCount
        var sampleRate: Double
        var bitRate: Int
    }

    /// AAC-LC in Apple's encoder tops out at 48 kHz.
    static let maxSampleRate: Double = 48_000

    /// Remote: stereo at 96 kbps (mono at 64 kbps if the source is mono).
    /// Mic: always mono at 64 kbps; multichannel arrays are mixed down.
    /// The bit rate is clamped to what the encoder accepts at that rate.
    static func plan(for role: TrackEntry.Name, source: AVAudioFormat) -> Plan {
        let channels: AVAudioChannelCount = role == .mic ? 1 : min(source.channelCount, 2)
        let rate = min(source.sampleRate, maxSampleRate)
        let target = channels == 2 ? 96_000 : 64_000
        return Plan(channels: channels, sampleRate: rate,
                    bitRate: supportedBitRate(near: target, sampleRate: rate, channels: channels))
    }

    /// Encodes `source` into `destination`. Returns the source duration in seconds.
    static func encode(source: URL, to destination: URL, role: TrackEntry.Name,
                       progress: (Double) -> Void, isCancelled: () -> Bool) throws -> Double {
        let input = try AVAudioFile(forReading: source)
        let inFormat = input.processingFormat
        let plan = plan(for: role, source: inFormat)
        guard let mixFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inFormat.sampleRate,
                                            channels: plan.channels, interleaved: false),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: plan.sampleRate,
                                            channels: plan.channels, interleaved: false),
              let readBuffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AudioWork.chunkFrames),
              let mixBuffer = AVAudioPCMBuffer(pcmFormat: mixFormat, frameCapacity: AudioWork.chunkFrames)
        else { throw Compressor.Failure.encodingFailed("unsupported source format \(inFormat)") }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: plan.sampleRate,
            AVNumberOfChannelsKey: plan.channels,
            AVEncoderBitRateKey: plan.bitRate,
        ]
        // The writer finishes its file when it is released at the end of this scope.
        do {
            let output = try AVAudioFile(forWriting: destination, settings: settings,
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            let resampler = plan.sampleRate == inFormat.sampleRate
                ? nil : try Resampler(from: mixFormat, to: outFormat)
            let total = max(Double(input.length), 1)
            while input.framePosition < input.length {
                if isCancelled() { throw CancellationError() }
                try input.read(into: readBuffer, frameCount: AudioWork.chunkFrames)
                guard readBuffer.frameLength > 0 else { break }
                mix(readBuffer, into: mixBuffer)
                if let resampler {
                    try resampler.convert(mixBuffer) { try output.write(from: $0) }
                } else {
                    try output.write(from: mixBuffer)
                }
                progress(Double(input.framePosition) / total)
            }
            try resampler?.finish { try output.write(from: $0) }
        }
        return Double(input.length) / inFormat.sampleRate
    }

    /// Copies `source` into `target`'s channel count: mono is the mean of all
    /// source channels; stereo takes the first two (or duplicates a mono source).
    static func mix(_ source: AVAudioPCMBuffer, into target: AVAudioPCMBuffer) {
        let frames = source.frameLength
        target.frameLength = frames
        guard let src = source.floatChannelData, let dst = target.floatChannelData else { return }
        let n = vDSP_Length(frames)
        let srcCount = Int(source.format.channelCount)
        if target.format.channelCount == 1 {
            dst[0].update(from: src[0], count: Int(frames))
            guard srcCount > 1 else { return }
            for c in 1..<srcCount { vDSP_vadd(dst[0], 1, src[c], 1, dst[0], 1, n) }
            var scale = 1 / Float(srcCount)
            vDSP_vsmul(dst[0], 1, &scale, dst[0], 1, n)
        } else {
            for c in 0..<Int(target.format.channelCount) {
                dst[c].update(from: src[min(c, srcCount - 1)], count: Int(frames))
            }
        }
    }

    /// The highest bit rate the AAC encoder accepts that does not exceed
    /// `target` (or the lowest it accepts, if all are higher). Low sample rates
    /// reject 64 kbps mono, e.g. 16 kHz Bluetooth headset mics.
    static func supportedBitRate(near target: Int, sampleRate: Double, channels: AVAudioChannelCount) -> Int {
        let rates = applicableBitRates(sampleRate: sampleRate, channels: channels)
        return rates.filter { $0 <= target }.max() ?? rates.min() ?? target
    }

    private static func applicableBitRates(sampleRate: Double, channels: AVAudioChannelCount) -> [Int] {
        var pcm = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: channels,
            mBitsPerChannel: 32, mReserved: 0)
        var aac = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0, mBytesPerPacket: 0,
            mFramesPerPacket: 1024, mBytesPerFrame: 0, mChannelsPerFrame: channels, mBitsPerChannel: 0,
            mReserved: 0)
        var converter: AudioConverterRef?
        guard AudioConverterNew(&pcm, &aac, &converter) == noErr, let converter else { return [] }
        defer { AudioConverterDispose(converter) }
        var size: UInt32 = 0
        guard AudioConverterGetPropertyInfo(converter, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr,
              size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioConverterGetProperty(converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr
        else { return [] }
        return ranges.map { Int($0.mMaximum) }
    }
}

/// Streaming sample-rate conversion (same channel count) with AVAudioConverter.
private final class Resampler {
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer

    init(from: AVAudioFormat, to: AVAudioFormat) throws {
        let ratio = to.sampleRate / from.sampleRate
        guard let converter = AVAudioConverter(from: from, to: to),
              let output = AVAudioPCMBuffer(pcmFormat: to,
                                            frameCapacity: AVAudioFrameCount(Double(AudioWork.chunkFrames) * ratio) + 1024)
        else { throw Compressor.Failure.encodingFailed("no converter \(from.sampleRate) → \(to.sampleRate) Hz") }
        self.converter = converter
        self.output = output
    }

    /// Feeds one input buffer and hands every produced buffer to `sink`.
    func convert(_ input: AVAudioPCMBuffer, sink: (AVAudioPCMBuffer) throws -> Void) throws {
        // The converter calls the block synchronously inside `convert`, but the
        // macOS 26 SDK marks it @Sendable, so the state travels in a box.
        let feed = OneShotFeed(input)
        try drain(sink) { _, status in
            guard let buffer = feed.take() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return buffer
        }
    }

    /// Flushes the converter's tail at end of stream.
    func finish(sink: (AVAudioPCMBuffer) throws -> Void) throws {
        try drain(sink) { _, status in
            status.pointee = .endOfStream
            return nil
        }
    }

    private func drain(_ sink: (AVAudioPCMBuffer) throws -> Void,
                       input: @escaping AVAudioConverterInputBlock) throws {
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error, withInputFrom: input)
            if let error { throw error }
            if output.frameLength > 0 { try sink(output) }
            if status != .haveData { return }
        }
    }
}

/// Hands its buffer out once. Used only on the thread that runs `convert`.
private final class OneShotFeed: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
    func take() -> AVAudioPCMBuffer? {
        defer { buffer = nil }
        return buffer
    }
}

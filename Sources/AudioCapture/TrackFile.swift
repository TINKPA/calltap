import AVFoundation
import CallTapCore

/// The CAF of one track: fixed format at open (Float32, interleaved, the first
/// source's rate and channel count), audio placed by `AlignedWriter`, later
/// sources converted to the fixed format. Confined to the writer queue.
final class TrackFile {
    let format: AVAudioFormat
    private(set) var aligned: AlignedWriter
    private var file: AVAudioFile?
    private let scratch: AVAudioPCMBuffer
    private var conversion: Conversion?
    private var loggedWriteError = false

    /// Frames per file write; also the size of the reused scratch buffer.
    private static let blockFrames: AVAudioFrameCount = 8192

    private struct Conversion {
        let sourceRate: Double
        let sourceChannels: Int
        let converter: AVAudioConverter
        var input: AVAudioPCMBuffer
        var output: AVAudioPCMBuffer
    }

    init(url: URL, sampleRate: Double, channels: Int, t0: UInt64) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(channels), interleaved: true),
              let scratch = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: Self.blockFrames) else {
            throw CoreAudioError("creating a \(sampleRate) Hz \(channels) ch format", kAudioHardwareUnsupportedOperationError)
        }
        self.format = format
        self.scratch = scratch
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        aligned = AlignedWriter(sampleRate: sampleRate, channels: channels, t0: t0)
    }

    /// Places and writes one chunk of interleaved frames in the source format.
    func append(_ samples: UnsafePointer<Float>, frames: Int, hostTime: UInt64,
                sourceRate: Double, sourceChannels: Int) {
        if sourceRate == format.sampleRate && sourceChannels == Int(format.channelCount) {
            write(samples, frames: frames, hostTime: hostTime)
            return
        }
        guard let output = convert(samples, frames: frames, sourceRate: sourceRate,
                                   sourceChannels: sourceChannels),
              let data = output.floatChannelData?[0] else { return }
        write(data, frames: Int(output.frameLength), hostTime: hostTime)
    }

    /// Fixes the end frame (see `AlignedWriter.end(at:)`).
    func end(at hostTime: UInt64) { aligned.end(at: hostTime) }

    /// Pads to the end frame and closes the file.
    func finish() {
        writeSilence(aligned.finish())
        if #available(macOS 15.0, *) { file?.close() }
        file = nil
    }

    // MARK: Private

    private func write(_ samples: UnsafePointer<Float>, frames: Int, hostTime: UInt64) {
        let placement = aligned.place(frames: frames, hostTime: hostTime)
        writeSilence(placement.silence)
        let channels = Int(format.channelCount)
        var offset = placement.skip
        let end = placement.skip + placement.write
        while offset < end {
            let count = min(end - offset, Int(Self.blockFrames))
            scratch.floatChannelData![0].update(from: samples + offset * channels, count: count * channels)
            scratch.frameLength = AVAudioFrameCount(count)
            commit(scratch)
            offset += count
        }
    }

    private func writeSilence(_ frames: Int64) {
        guard frames > 0 else { return }
        let channels = Int(format.channelCount)
        scratch.floatChannelData![0].update(repeating: 0, count: Int(Self.blockFrames) * channels)
        var left = frames
        while left > 0 {
            let count = min(left, Int64(Self.blockFrames))
            scratch.frameLength = AVAudioFrameCount(count)
            commit(scratch)
            left -= count
        }
    }

    private func commit(_ buffer: AVAudioPCMBuffer) {
        do {
            try file?.write(from: buffer)
        } catch {
            if !loggedWriteError {
                loggedWriteError = true
                Log.capture.error("writing \(self.format.sampleRate) Hz track failed: \(error.localizedDescription)")
            }
        }
    }

    /// Resamples / remaps one chunk. Converter state carries across chunks of
    /// the same source, so there are no clicks at chunk boundaries.
    private func convert(_ samples: UnsafePointer<Float>, frames: Int, sourceRate: Double,
                         sourceChannels: Int) -> AVAudioPCMBuffer? {
        if conversion?.sourceRate != sourceRate || conversion?.sourceChannels != sourceChannels {
            conversion = makeConversion(sourceRate: sourceRate, sourceChannels: sourceChannels)
        }
        guard var conversion else { return nil }
        if conversion.input.frameCapacity < AVAudioFrameCount(frames) {
            guard let bigger = AVAudioPCMBuffer(pcmFormat: conversion.input.format,
                                                frameCapacity: AVAudioFrameCount(frames)) else { return nil }
            conversion.input = bigger
        }
        let needed = AVAudioFrameCount((Double(frames) * format.sampleRate / sourceRate).rounded(.up)) + 64
        if conversion.output.frameCapacity < needed {
            guard let bigger = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: needed) else { return nil }
            conversion.output = bigger
        }
        conversion.input.floatChannelData![0].update(from: samples, count: frames * sourceChannels)
        conversion.input.frameLength = AVAudioFrameCount(frames)
        conversion.output.frameLength = 0
        self.conversion = conversion

        nonisolated(unsafe) let input = conversion.input
        nonisolated(unsafe) var supplied = false
        var error: NSError?
        let status = conversion.converter.convert(to: conversion.output, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        guard status != .error, conversion.output.frameLength > 0 else { return nil }
        return conversion.output
    }

    private func makeConversion(sourceRate: Double, sourceChannels: Int) -> Conversion? {
        guard let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sourceRate,
                                         channels: AVAudioChannelCount(sourceChannels), interleaved: true),
              let converter = AVAudioConverter(from: source, to: format),
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: 4096),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else {
            Log.capture.error("no converter from \(sourceRate) Hz \(sourceChannels) ch")
            return nil
        }
        converter.downmix = true
        converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
        Log.capture.info("converting \(sourceRate) Hz \(sourceChannels) ch into the track's fixed format")
        return Conversion(sourceRate: sourceRate, sourceChannels: sourceChannels,
                          converter: converter, input: input, output: output)
    }
}

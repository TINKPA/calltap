@testable import AudioCapture
import AVFoundation
import Foundation

/// Host ticks for `seconds`, for building synthetic timestamps.
func ticks(_ seconds: Double) -> UInt64 { HostTime.ticks(forSeconds: seconds) }

/// A fresh directory under the system temp folder (the OS cleans it); tests
/// never touch a real library.
func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("calltap-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Reads a whole CAF back as interleaved samples.
func readFile(_ url: URL) throws -> (format: AVAudioFormat, frames: Int, samples: [Float]) {
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
    let frames = AVAudioFrameCount(file.length)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: max(frames, 1)) else {
        return (file.processingFormat, 0, [])
    }
    try file.read(into: buffer)
    let count = Int(buffer.frameLength) * Int(file.processingFormat.channelCount)
    let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: count))
    return (file.processingFormat, Int(file.length), samples)
}

/// `count` interleaved frames of a constant non-zero value.
func constantFrames(_ count: Int, channels: Int, value: Float = 0.25) -> [Float] {
    [Float](repeating: value, count: count * channels)
}

import AVFoundation
import CallTapCore
import Foundation
import os
@testable import Library

/// A throwaway directory per test, with its own trash next to it so tests
/// never touch the user's Trash.
struct Sandbox {
    let base: URL
    var root: URL { base.appendingPathComponent("Library") }
    var trashDir: URL { base.appendingPathComponent("Trash") }
    var trasher: Trasher { .into(trashDir) }

    init() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("calltap-library-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Library"),
                                                withIntermediateDirectories: true)
    }

    func store() -> SessionStore { SessionStore(root: root, trasher: trasher) }

    func trashed() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: trashDir.path)) ?? []).sorted()
    }
}

let zoomDetection = DetectionInfo(mode: .auto, trigger: "output+mic")
let oneHourAgo = Date().addingTimeInterval(-3600)

enum AudioFixture {
    /// Writes a sine tone. `.caf` → Float32 PCM; `.m4a` → AAC.
    static func write(_ url: URL, seconds: Double, sampleRate: Double = 48_000, channels: AVAudioChannelCount,
                      amplitude: Float = 0.25) throws {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        if url.pathExtension == "m4a" {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let total = AVAudioFrameCount(seconds * sampleRate)
        let chunk: AVAudioFrameCount = 8192
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk)!
        var written: AVAudioFrameCount = 0
        while written < total {
            let n = min(chunk, total - written)
            buffer.frameLength = n
            for c in 0..<Int(channels) {
                for i in 0..<Int(n) {
                    let t = Float(Int(written) + i) / Float(sampleRate)
                    buffer.floatChannelData![c][i] = amplitude * sinf(2 * .pi * 440 * t + Float(c))
                }
            }
            try file.write(from: buffer)
            written += n
        }
    }

    /// A file of exactly `Compressor.headerOnlyBytes` bytes, like a CAF that got no audio.
    static func writeHeaderOnly(_ url: URL) throws {
        try Data(count: Compressor.headerOnlyBytes).write(to: url)
    }

    static func setModified(_ url: URL, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    static func format(of url: URL) throws -> AVAudioFormat {
        try AVAudioFile(forReading: url).fileFormat
    }
}

/// Collects values from a callback across threads.
final class Recorder<T: Sendable>: Sendable {
    private let items = OSAllocatedUnfairLock(initialState: [T]())
    func add(_ item: T) { items.withLock { $0.append(item) } }
    var values: [T] { items.withLock { $0 } }
}

/// Waits for the first stream element matching `predicate`, or nil after `timeout`.
func firstChange(in stream: AsyncStream<SessionStore.Change>, within timeout: Duration,
                 where predicate: @escaping @Sendable (SessionStore.Change) -> Bool) async -> SessionStore.Change? {
    await withTaskGroup(of: SessionStore.Change?.self) { group in
        group.addTask {
            for await change in stream where predicate(change) { return change }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

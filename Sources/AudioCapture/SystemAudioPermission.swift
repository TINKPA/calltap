import AVFoundation
import CallTapCore
import CoreAudio
import Foundation

/// The "Screen & System Audio Recording" permission that process taps need (§5.2, §8).
///
/// There is no public API to read it: a denied tap returns `noErr` and records
/// zeros. `preflight()` uses the TCC SPI (`TCCAccessPreflight` on
/// `kTCCServiceAudioCapture`, loaded with `dlopen`, as AudioCap does) and returns
/// `.unknown` when the SPI is missing. `selfTest()` is the public-API truth:
/// a private tap on our own process plays a 0.5 s quiet tone; non-zero samples
/// prove the grant, and starting the device triggers the system prompt.
public enum SystemAudioPermission {
    public enum Status: String, Sendable, Codable { case granted, denied, notDetermined, unknown }

    public enum SelfTestResult: Sendable, Equatable {
        case granted(peakDB: Double)
        /// Only zeros arrived: denied, or the prompt is still on screen.
        case silent
        case failed(message: String)
    }

    public static func preflight() -> Status {
        guard let preflight = TCC.shared.preflight else { return .unknown }
        return status(fromPreflight: preflight(TCC.service, nil))
    }

    /// Asks the system to show the prompt (SPI `TCCAccessRequest`), else falls back to `selfTest()`.
    public static func request() async -> Status {
        if let request = TCC.shared.request {
            return await withCheckedContinuation { continuation in
                request(TCC.service, nil) { granted in
                    continuation.resume(returning: granted ? .granted : .denied)
                }
            }
        }
        return status(fromSelfTest: await selfTest())
    }

    /// Taps our own process (privately, muted, so nothing is heard) while it
    /// plays a quiet tone for 0.5 s. Starting the tap's device is what shows
    /// the system prompt the first time.
    public static func selfTest() async -> SelfTestResult {
        let test = SelfTest()
        do {
            try test.start()
        } catch {
            test.stop()
            return .failed(message: String(describing: error))
        }
        try? await Task.sleep(nanoseconds: 600_000_000)
        let peak = test.stop()
        return peak > 0 ? .granted(peakDB: Level.dBFS(peak: peak)) : .silent
    }

    /// System Settings › Privacy & Security › Screen & System Audio Recording.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!

    // MARK: Mapping (internal for tests)

    /// `TCCAccessPreflight` returns 0 granted, 1 denied, 2 not yet asked.
    static func status(fromPreflight result: Int32) -> Status {
        switch result {
        case 0: .granted
        case 1: .denied
        case 2: .notDetermined
        default: .unknown
        }
    }

    /// Silence cannot tell "denied" from "prompt still on screen".
    static func status(fromSelfTest result: SelfTestResult) -> Status {
        if case .granted = result { return .granted }
        return .unknown
    }
}

// MARK: - TCC SPI

/// `TCCAccessPreflight` / `TCCAccessRequest`, looked up at runtime so a
/// system without them degrades to `.unknown` instead of failing to launch.
private struct TCC: Sendable {
    typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    static var service: CFString { "kTCCServiceAudioCapture" as CFString }
    static let shared = TCC()

    let preflight: Preflight?
    let request: Request?

    private init() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)
                ?? dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW) else {
            preflight = nil
            request = nil
            return
        }
        preflight = dlsym(handle, "TCCAccessPreflight").map { unsafeBitCast($0, to: Preflight.self) }
        request = dlsym(handle, "TCCAccessRequest").map { unsafeBitCast($0, to: Request.self) }
    }
}

// MARK: - Self-test

/// A tone generator plus a muted private tap on our own process.
private final class SelfTest: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private var session: ProcessTapSession?
    /// Non-zero once the muted tap runs; until then the tone is silence, so
    /// nothing is ever audible. A lock-free counter, read on the render thread.
    private let toneOn = makeMonotonicCounter()

    func start() throws {
        let format = engine.outputNode.inputFormat(forBus: 0)
        let rate = format.sampleRate > 0 ? format.sampleRate : 48_000
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw CoreAudioError("making the self-test tone format", kAudioHardwareUnsupportedOperationError)
        }
        let step = 2 * Double.pi * 440 / rate
        let toneOn = toneOn
        nonisolated(unsafe) var phase = 0.0
        let tone = AVAudioSourceNode(format: mono) { _, _, frameCount, buffers in
            let gain: Float = toneOn.load() > 0 ? 0.05 : 0   // about -26 dBFS
            let list = UnsafeMutableAudioBufferListPointer(buffers)
            for buffer in list {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                var p = phase
                for i in 0..<Int(frameCount) {
                    data[i] = Float(sin(p)) * gain
                    p += step
                }
            }
            phase = (phase + step * Double(frameCount)).truncatingRemainder(dividingBy: 2 * .pi)
            return noErr
        }
        engine.attach(tone)
        engine.connect(tone, to: engine.mainMixerNode, format: mono)
        try engine.start()

        // Our process gets an audio object once it does IO; give it a moment.
        var object: AudioObjectID?
        for _ in 0..<20 {
            object = AudioObject.processObject(forPID: getpid())
            if object != nil { break }
            usleep(10_000)
        }
        guard let object else {
            throw CoreAudioError("finding our own audio process object", kAudioHardwareBadObjectError)
        }
        let session = try ProcessTapSession(processes: [object], bundleIDs: [], muteBehavior: .muted)
        self.session = session
        try session.start()
        toneOn.add(1)
    }

    /// Stops everything and returns the peak of what the tap captured.
    @discardableResult
    func stop() -> Float {
        engine.stop()
        guard let session else { return 0 }
        session.invalidate()
        self.session = nil
        let ring = session.stream.ring
        let scratch = UnsafeMutablePointer<Float>.allocate(capacity: 65_536 * ring.channels)
        defer { scratch.deallocate() }
        var peak: Float = 0
        while let chunk = ring.read(into: scratch, capacity: 65_536) {
            peak = max(peak, Level.peak(of: scratch, count: chunk.frames * ring.channels))
        }
        return peak
    }
}

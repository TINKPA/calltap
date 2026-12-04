import CallTapCore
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

    public static func preflight() -> Status { .unknown }

    /// Asks the system to show the prompt (SPI `TCCAccessRequest`), else falls back to `selfTest()`.
    public static func request() async -> Status { .unknown }

    public static func selfTest() async -> SelfTestResult { .failed(message: "not implemented yet") }

    /// System Settings › Privacy & Security › Screen & System Audio Recording.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!
}

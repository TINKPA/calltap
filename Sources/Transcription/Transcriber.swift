import CallTapCore
import Foundation

/// A speech-to-text engine (§5.6).
public protocol Transcriber: Sendable {
    /// Stable id stored in the manifest, e.g. "apple.speechtranscriber".
    static var id: String { get }
    func availability(locale: Locale) async -> Availability
    /// Downloads the model when needed.
    func prepare(locale: Locale) async throws
    func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error>
}

/// Picks the engine for a locale on this OS: SpeechTranscriber, then
/// DictationTranscriber for locales it lacks (macOS 26+), else the legacy
/// SFSpeechRecognizer engine on 14.4–15.
public enum TranscriberChooser {
    public static func engine(for locale: Locale) async -> (any Transcriber)? {
        nil
    }
}

/// `SpeechAnalyzer` + `SpeechTranscriber` on the whole file (macOS 26+).
public struct SpeechTranscriberEngine: Transcriber {
    public static let id = "apple.speechtranscriber"
    public init() {}
    public func availability(locale: Locale) async -> Availability { .unsupported(reason: "not implemented yet") }
    public func prepare(locale: Locale) async throws { throw NotImplemented("SpeechTranscriberEngine.prepare") }
    public func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error> {
        AsyncThrowingStream { $0.finish(throwing: NotImplemented("SpeechTranscriberEngine.transcribe")) }
    }
}

/// `DictationTranscriber`, only for locales `SpeechTranscriber` lacks (macOS 26+).
public struct DictationEngine: Transcriber {
    public static let id = "apple.dictationtranscriber"
    public init() {}
    public func availability(locale: Locale) async -> Availability { .unsupported(reason: "not implemented yet") }
    public func prepare(locale: Locale) async throws { throw NotImplemented("DictationEngine.prepare") }
    public func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error> {
        AsyncThrowingStream { $0.finish(throwing: NotImplemented("DictationEngine.transcribe")) }
    }
}

/// On-device `SFSpeechRecognizer`, chunked into ≤ 55 s pieces (macOS 14.4–15).
public struct LegacySpeechEngine: Transcriber {
    public static let id = "apple.sfspeechrecognizer"
    public static let maxChunkSeconds: Double = 55
    public init() {}
    public func availability(locale: Locale) async -> Availability { .unsupported(reason: "not implemented yet") }
    public func prepare(locale: Locale) async throws { throw NotImplemented("LegacySpeechEngine.prepare") }
    public func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error> {
        AsyncThrowingStream { $0.finish(throwing: NotImplemented("LegacySpeechEngine.transcribe")) }
    }
}

import CallTapCore
import Foundation

/// A speech-to-text engine (§5.6).
public protocol Transcriber: Sendable {
    /// Stable id stored in the manifest, e.g. "apple.speechtranscriber".
    static var id: String { get }
    func availability(locale: Locale) async -> Availability
    /// Downloads the model when needed.
    func prepare(locale: Locale) async throws
    /// Same as `prepare(locale:)`, reporting download progress (0…1) so
    /// Settings can show a progress bar. Called from an arbitrary task.
    func prepare(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error>
}

extension Transcriber {
    /// Engines with nothing to download finish at once.
    public func prepare(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await prepare(locale: locale)
        progress(1)
    }
}

/// Why a transcription could not run. Messages are user-facing (Library
/// window, manifest `.failed`), so they say what to do, not what broke inside.
public enum TranscriptionError: Error, Sendable, Equatable, LocalizedError {
    /// The engine needs a newer macOS than this one.
    case requiresNewerOS(String)
    /// No engine recognises this language on this Mac.
    case unsupportedLocale(String)
    /// The speech model for this locale is not on the Mac yet; `prepare()` downloads it.
    case modelNotInstalled(String)
    /// Speech recognition was refused in System Settings › Privacy & Security.
    case notAuthorized
    /// The audio file could not be opened or read.
    case unreadableAudio(String)
    /// The recogniser itself failed.
    case recognitionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .requiresNewerOS(let version):
            String(localized: "This transcription engine needs macOS \(version) or later.", bundle: .module)
        case .unsupportedLocale(let id):
            String(localized: "On-device transcription does not support \(LocaleCatalog.displayName(for: id)) on this Mac.",
                   bundle: .module)
        case .modelNotInstalled(let id):
            String(localized: "The speech model for \(LocaleCatalog.displayName(for: id)) is not installed. Download it in Settings › Transcription.",
                   bundle: .module)
        case .notAuthorized:
            String(localized: "Speech recognition is turned off for CallTap in System Settings › Privacy & Security › Speech Recognition.",
                   bundle: .module)
        case .unreadableAudio(let detail):
            String(localized: "The recording could not be read: \(detail)", bundle: .module)
        case .recognitionFailed(let detail):
            String(localized: "Speech recognition failed: \(detail)", bundle: .module)
        }
    }
}

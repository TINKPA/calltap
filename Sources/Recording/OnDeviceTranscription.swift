import CallTapCore
import Foundation
import Transcription

/// Picks a ready on-device speech engine for a locale, or says in plain
/// words why there is none. Shared by the post-processing queue and
/// `calltap transcribe`, so both give the same reasons.
public enum OnDeviceTranscription {
    public enum Unavailable: Error, Sendable, Equatable, CustomStringConvertible {
        /// No engine on this OS handles the locale.
        case noEngine(locale: String)
        /// The engine exists but its model is not installed; Settings › Transcription downloads it.
        case needsDownload(locale: String)
        case unsupported(reason: String)

        public var description: String {
            switch self {
            case .noEngine(let locale):
                String(localized: "No on-device speech recognizer for \(locale) on this Mac.", bundle: .module)
            case .needsDownload(let locale):
                String(localized: "The speech model for \(locale) is not downloaded yet. Download it in Settings › Transcription, then retry.", bundle: .module)
            case .unsupported(let reason):
                reason
            }
        }
    }

    /// The engine to use for `locale`. Never downloads a model by itself:
    /// a several-hundred-MB download is the user's choice, made in Settings.
    public static func engine(for locale: Locale) async -> Result<any Transcriber, Unavailable> {
        await engine(for: locale, choose: TranscriberChooser.engine(for:))
    }

    static func engine(for locale: Locale,
                       choose: @Sendable (Locale) async -> (any Transcriber)?) async -> Result<any Transcriber, Unavailable> {
        let name = locale.identifier(.bcp47)
        guard let engine = await choose(locale) else { return .failure(.noEngine(locale: name)) }
        switch await engine.availability(locale: locale) {
        case .ready: return .success(engine)
        case .needsDownload: return .failure(.needsDownload(locale: name))
        case .unsupported(let reason): return .failure(.unsupported(reason: reason))
        }
    }

    /// Transcribes one file with the engine for `locale`: `calltap transcribe`.
    /// Returns the engine's id and its segments as they are recognized.
    public static func transcribe(_ audio: URL, locale: Locale) async throws(Unavailable)
        -> (engine: String, segments: AsyncThrowingStream<Segment, any Error>) {
        let engine = try await engine(for: locale).get()
        return (id(of: engine), engine.transcribe(audio, locale: locale))
    }

    /// Stable id of `engine`, as stored in the manifest.
    public static func id(of engine: any Transcriber) -> String {
        type(of: engine).id
    }
}

import CallTapCore
import Foundation
import Speech

/// `DictationTranscriber`, only for locales `SpeechTranscriber` lacks (macOS 26+):
/// ru, nl, pl, th, vi, tr, uk, ar and others.
///
/// Its results can span about two minutes, so each one is split into
/// sentence-sized segments at sentence punctuation (and long pauses), timed
/// by the run-level `audioTimeRange`.
public struct DictationEngine: Transcriber {
    public static let id = "apple.dictationtranscriber"
    public init() {}

    /// The locale this engine would use, with a full region, or nil if
    /// unsupported or below macOS 26.
    public static func resolvedLocale(for locale: Locale) async -> Locale? {
        guard #available(macOS 26, *) else { return nil }
        return await DictationTranscriber.supportedLocale(equivalentTo: LocaleCatalog.withRegion(locale))
    }

    public func availability(locale: Locale) async -> Availability {
        guard #available(macOS 26, *) else { return .unsupported(reason: String(localized: "Needs macOS 26 or later.", bundle: .module)) }
        guard let resolved = await Self.resolvedLocale(for: locale) else {
            return .unsupported(reason: TranscriptionError.unsupportedLocale(locale.identifier(.bcp47)).localizedDescription)
        }
        return await SpeechAssets.availability(of: Self.module(resolved), locale: resolved,
                                               installed: await DictationTranscriber.installedLocales)
    }

    public func prepare(locale: Locale) async throws {
        try await prepare(locale: locale) { _ in }
    }

    /// Downloads the model through `AssetInventory`. This is a system-wide
    /// install shared with other apps; only call it after the user asked.
    public func prepare(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard #available(macOS 26, *) else { throw TranscriptionError.requiresNewerOS("26") }
        guard let resolved = await Self.resolvedLocale(for: locale) else {
            throw TranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
        }
        try await SpeechAssets.install(module: Self.module(resolved), locale: resolved, progress: progress)
    }

    public func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error> {
        SegmentStream.make { yield in
            guard #available(macOS 26, *) else { throw TranscriptionError.requiresNewerOS("26") }
            guard let resolved = await Self.resolvedLocale(for: locale) else {
                throw TranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
            }
            let module = Self.module(resolved)
            guard await SpeechAssets.availability(of: module, locale: resolved,
                                                  installed: await DictationTranscriber.installedLocales) == .ready else {
                throw TranscriptionError.modelNotInstalled(resolved.identifier(.bcp47))
            }
            try await AnalyzerRun.run(audio, module: module, results: module.results) { result in
                for segment in SegmentBuilder.sentences(from: TimedRun.runs(in: result.text),
                                                        fallback: result.range.seconds) {
                    yield(segment)
                }
            }
        }
    }

    @available(macOS 26, *)
    static func module(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                             reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }
}

import CallTapCore
import Foundation
import Speech

/// `SpeechAnalyzer` + `SpeechTranscriber` on the whole file (macOS 26+).
///
/// No chunking: a 60-minute file took 13.7 s in Phase 1 and came back as
/// sentence-sized results, so each result becomes one `Segment`.
public struct SpeechTranscriberEngine: Transcriber {
    public static let id = "apple.speechtranscriber"
    public init() {}

    /// The locale this engine would use, with a full region (zh-Hans → zh-CN,
    /// en → the user's English region), or nil if unsupported or below macOS 26.
    public static func resolvedLocale(for locale: Locale) async -> Locale? {
        guard #available(macOS 26, *), SpeechTranscriber.isAvailable else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: LocaleCatalog.withRegion(locale))
    }

    public func availability(locale: Locale) async -> Availability {
        guard #available(macOS 26, *) else { return .unsupported(reason: String(localized: "Needs macOS 26 or later.", bundle: .module)) }
        guard SpeechTranscriber.isAvailable else { return .unsupported(reason: String(localized: "Not available on this Mac.", bundle: .module)) }
        guard let resolved = await Self.resolvedLocale(for: locale) else {
            return .unsupported(reason: TranscriptionError.unsupportedLocale(locale.identifier(.bcp47)).localizedDescription)
        }
        return await SpeechAssets.availability(of: Self.module(resolved), locale: resolved,
                                               installed: await SpeechTranscriber.installedLocales)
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
                                                  installed: await SpeechTranscriber.installedLocales) == .ready else {
                throw TranscriptionError.modelNotInstalled(resolved.identifier(.bcp47))
            }
            try await AnalyzerRun.run(audio, module: module, results: module.results) { result in
                if let segment = SegmentBuilder.segment(from: TimedRun.runs(in: result.text),
                                                        fallback: result.range.seconds) {
                    yield(segment)
                }
            }
        }
    }

    @available(macOS 26, *)
    static func module(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }
}

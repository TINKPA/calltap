import Foundation
import Speech

/// Picks the engine for a locale on this OS: SpeechTranscriber, then
/// DictationTranscriber for locales it lacks (macOS 26+), else the legacy
/// SFSpeechRecognizer engine on 14.4–15.
public enum TranscriberChooser {
    /// Nil when no engine can transcribe `locale` on this Mac. A returned
    /// engine may still need a model download: check `availability`.
    public static func engine(for locale: Locale) async -> (any Transcriber)? {
        if #available(macOS 26, *) {
            if await SpeechTranscriberEngine.resolvedLocale(for: locale) != nil { return SpeechTranscriberEngine() }
            if await DictationEngine.resolvedLocale(for: locale) != nil { return DictationEngine() }
        }
        guard LegacySpeechEngine.resolvedLocale(for: locale) != nil else { return nil }
        return LegacySpeechEngine()
    }

    /// `locale` as the chosen engine will use it, with a full region: the
    /// value to store in Settings and the manifest (bare "en" would
    /// otherwise resolve to a different English per engine).
    public static func resolvedLocale(for locale: Locale) async -> Locale? {
        if #available(macOS 26, *) {
            if let resolved = await SpeechTranscriberEngine.resolvedLocale(for: locale) { return resolved }
            if let resolved = await DictationEngine.resolvedLocale(for: locale) { return resolved }
        }
        return LegacySpeechEngine.resolvedLocale(for: locale)
    }

    /// Every language this Mac can transcribe, for the Settings picker,
    /// sorted by display name. On macOS 26+ that is the union of
    /// SpeechTranscriber's and DictationTranscriber's locales (each listed
    /// with the engine that will run it); some may still need a download.
    /// Below 26 it is the recogniser locales with an on-device model.
    public static func supportedLocales() async -> [TranscriptionLocale] {
        var options: [TranscriptionLocale] = []
        if #available(macOS 26, *) {
            var seen = Set<String>()
            if SpeechTranscriber.isAvailable {
                for locale in await SpeechTranscriber.supportedLocales where seen.insert(locale.identifier(.bcp47)).inserted {
                    options.append(LocaleCatalog.option(locale, engineID: SpeechTranscriberEngine.id))
                }
            }
            for locale in await DictationTranscriber.supportedLocales where seen.insert(locale.identifier(.bcp47)).inserted {
                options.append(LocaleCatalog.option(locale, engineID: DictationEngine.id))
            }
        } else {
            for locale in SFSpeechRecognizer.supportedLocales()
            where SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true {
                options.append(LocaleCatalog.option(locale, engineID: LegacySpeechEngine.id))
            }
        }
        return options.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }
}

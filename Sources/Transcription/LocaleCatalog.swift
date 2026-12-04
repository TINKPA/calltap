import Foundation

/// One choice in Settings › Transcription › Language.
public struct TranscriptionLocale: Sendable, Hashable, Identifiable {
    /// Always carries a region, e.g. en-US, zh-CN.
    public let locale: Locale
    /// The `Transcriber.id` that will handle it on this Mac.
    public let engineID: String
    /// In the user's interface language, e.g. "Chinese (China mainland)".
    public let displayName: String

    /// BCP-47 tag, the value stored in Settings and the manifest.
    public var id: String { locale.identifier(.bcp47) }

    public init(locale: Locale, engineID: String, displayName: String) {
        self.locale = locale
        self.engineID = engineID
        self.displayName = displayName
    }
}

/// Locale naming and region completion shared by the engines.
public enum LocaleCatalog {
    /// Name of a locale in the user's interface language, falling back to the tag.
    public static func displayName(for identifier: String, in language: Locale = .current) -> String {
        language.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// Adds a region to a bare language before an engine resolves it, because
    /// the engines pick surprising ones on their own (bare "en" resolves to
    /// en-AU or en-NZ in `SpeechTranscriber`). Prefers the user's own region
    /// when the language matches theirs, else the language's likely region
    /// (en → US, zh-Hans → CN, zh-Hant → TW).
    public static func withRegion(_ locale: Locale, current: Locale = .current) -> Locale {
        if locale.region != nil { return locale }
        let language = locale.language
        if language.languageCode == current.language.languageCode,
           language.script == nil || language.script == current.language.script,
           let region = current.region {
            return Locale(identifier: "\(language.minimalIdentifier)-\(region.identifier)")
        }
        return Locale(identifier: language.maximalIdentifier)
    }

    /// Two locales name the same engine language when their BCP-47 tags match.
    static func same(_ a: Locale, _ b: Locale) -> Bool {
        a.identifier(.bcp47) == b.identifier(.bcp47)
    }

    static func option(_ locale: Locale, engineID: String) -> TranscriptionLocale {
        let tag = locale.identifier(.bcp47)
        return TranscriptionLocale(locale: Locale(identifier: tag), engineID: engineID,
                                   displayName: displayName(for: tag))
    }
}

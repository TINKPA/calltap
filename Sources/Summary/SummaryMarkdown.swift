import CallTapCore
import Foundation

extension SessionSummary {
    /// Most words a title keeps (§5.7). Counted with the system word breaker,
    /// so Chinese and Japanese titles are limited too.
    public static let maxTitleWords = 8
    /// Most key points kept.
    public static let maxBullets = 7

    /// `summary.md` with English headings; see `markdown(in:)`.
    public var markdown: String { markdown(in: Locale.Language(identifier: "en")) }

    /// `summary.md`: the title as the only `#` heading, then key points and,
    /// when there are any, unchecked action items, with the section headings
    /// in `language` (the language the summary is written in, so a Chinese
    /// call gets "要点" / "待办事项"). `init(markdown:)` reads either back,
    /// which is how the Library gets a session's display title.
    public func markdown(in language: Locale.Language) -> String {
        let headings = Headings(language)
        var out = "# \(Self.oneLine(title))\n\n## \(headings.keyPoints)\n\n"
        out += bullets.map { "- \(Self.oneLine($0))\n" }.joined()
        if !actionItems.isEmpty {
            out += "\n## \(headings.actionItems)\n\n"
            out += actionItems.map { "- [ ] \(Self.oneLine($0))\n" }.joined()
        }
        return out
    }

    /// The language a summary of `transcript` is written in: the one most of
    /// the speech is in, detected from the text; `fallback` (the transcription
    /// locale) when nothing can be detected. Use it for `markdown(in:)`.
    public static func language(of transcript: Transcript, fallback: Locale) -> Locale.Language {
        LanguageDirective.detect(in: transcript.lines.map(\.segment.text), fallback: fallback).language
    }

    /// Parses a `summary.md` written by `markdown`. Items checked off by the
    /// user (`- [x]`) are still action items. Returns nil when there is no title.
    public init?(markdown: String) {
        enum Section { case none, bullets, actions }
        var title: String?
        var bullets: [String] = []
        var actions: [String] = []
        var section = Section.none
        for raw in markdown.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("# "), title == nil {
                title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("## ") {
                let heading = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased()
                section = Headings.actionItemSpellings.contains(where: heading.hasPrefix) ? .actions
                    : Headings.keyPointSpellings.contains(where: heading.hasPrefix) ? .bullets : .none
            } else if line.hasPrefix("- ") {
                var item = String(line.dropFirst(2))
                for box in ["[ ] ", "[x] ", "[X] "] where item.hasPrefix(box) {
                    item = String(item.dropFirst(box.count))
                }
                switch section {
                case .bullets: bullets.append(item)
                case .actions: actions.append(item)
                case .none: break
                }
            }
        }
        guard let title, !title.isEmpty else { return nil }
        self.init(title: title, bullets: bullets, actionItems: actions)
    }

    /// Cleans what a small model tends to produce: stray list markers, repeated
    /// items, a title that runs long or ends in a full stop.
    public func normalized() -> SessionSummary {
        SessionSummary(title: Self.shortTitle(title),
                       bullets: Array(Self.cleanList(bullets).prefix(Self.maxBullets)),
                       actionItems: Self.cleanList(actionItems))
    }

    static func shortTitle(_ title: String) -> String {
        let text = oneLine(title).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’「」#*"))
        var end = text.endIndex
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { _, range, _, stop in
            words += 1
            if words == maxTitleWords {
                end = range.upperBound
                stop = true
            }
        }
        let short = text[..<end].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return short.isEmpty ? String(localized: "Untitled call", bundle: .module) : short
    }

    static func cleanList(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.compactMap { item in
            var text = oneLine(item)
            if let marker = text.range(of: #"^(?:[-*•·]|\d+[.)、])\s*"#, options: .regularExpression) {
                text.removeSubrange(marker)
            }
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { return nil }
            return text
        }
    }

    /// Collapses newlines and runs of spaces so an item stays one Markdown list line.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// `summary.md` section headings, in the summary's language rather than the
/// app's, looked up in this module's own strings.
struct Headings {
    let keyPoints: String
    let actionItems: String

    init(_ language: Locale.Language) {
        let locale = Locale(identifier: language.minimalIdentifier)
        keyPoints = Self.text("Key points", locale)
        actionItems = Self.text("Action items", locale)
    }

    /// Lower-cased headings in every shipped language, for reading a file back.
    static let keyPointSpellings = spellings("Key points")
    static let actionItemSpellings = spellings("Action items")

    private static func spellings(_ key: String.LocalizationValue) -> [String] {
        let languages = Set(Bundle.module.localizations + ["en"])
        return Set(languages.map { text(key, Locale(identifier: $0)).lowercased() }).sorted()
    }

    private static func text(_ key: String.LocalizationValue, _ locale: Locale) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }
}

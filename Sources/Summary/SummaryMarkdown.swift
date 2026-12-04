import Foundation

extension SessionSummary {
    /// Most words a title keeps (§5.7). Counted with the system word breaker,
    /// so Chinese and Japanese titles are limited too.
    public static let maxTitleWords = 8
    /// Most key points kept.
    public static let maxBullets = 7

    /// `summary.md`: the title as the only `#` heading, then key points and,
    /// when there are any, unchecked action items. `init(markdown:)` reads it back,
    /// which is how the Library gets a session's display title.
    public var markdown: String {
        var out = "# \(Self.oneLine(title))\n\n## Key points\n\n"
        out += bullets.map { "- \(Self.oneLine($0))\n" }.joined()
        if !actionItems.isEmpty {
            out += "\n## Action items\n\n"
            out += actionItems.map { "- [ ] \(Self.oneLine($0))\n" }.joined()
        }
        return out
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
                let heading = line.dropFirst(3).lowercased()
                section = heading.hasPrefix("action") ? .actions : heading.hasPrefix("key") ? .bullets : .none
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
        return short.isEmpty ? String(localized: "Untitled call") : short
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

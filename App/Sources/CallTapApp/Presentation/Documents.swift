import CallTapCore
import Foundation

/// `transcript.md` read back for display and click-to-seek. The file is the
/// source of truth (§5.6 format: `**Them** [00:00:04] text`), so the Library
/// shows exactly what the user's own tools see.
struct TranscriptDocument: Equatable, Sendable {
    struct Line: Identifiable, Equatable, Sendable {
        var id: Int
        var speaker: Speaker
        /// Seconds from the start of the session.
        var start: Double
        var text: String
    }

    var lines: [Line]

    nonisolated(unsafe) private static let lineRegex = /^\*\*(Me|Them)\*\*\s*\[(\d+):(\d{2}):(\d{2})\]\s*(.*)$/

    init(lines: [Line]) { self.lines = lines }

    /// Unknown lines (headings, blank lines) are skipped; a non-empty line
    /// that is not a speaker line continues the previous one.
    init(markdown: String) {
        var result: [Line] = []
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let m = try? Self.lineRegex.wholeMatch(in: line) {
                let hours: Double = Double(m.2) ?? 0
                let minutes: Double = Double(m.3) ?? 0
                let secs: Double = Double(m.4) ?? 0
                let seconds = hours * 3600 + minutes * 60 + secs
                result.append(Line(id: result.count, speaker: m.1 == "Me" ? .me : .them,
                                   start: seconds, text: String(m.5)))
            } else if !result.isEmpty {
                result[result.count - 1].text += "\n" + line
            }
        }
        lines = result
    }

    /// The line being spoken at `time`, for highlighting during playback.
    func lineID(at time: Double) -> Int? {
        lines.last { $0.start <= time + 0.25 }?.id
    }

    static func timestamp(_ seconds: Double) -> String { Formatters.clock(seconds) }
}

/// `summary.md` read back as a title plus sections of items. Tolerant of
/// format changes: any `#` heading is a section, `- [ ]` items are action
/// items, other list items and paragraphs are plain items.
struct SummaryDocument: Equatable, Sendable {
    struct Item: Equatable, Sendable, Hashable {
        var text: String
        /// nil = plain bullet; false/true = open/done action item.
        var done: Bool?
    }

    struct Section: Equatable, Sendable, Identifiable {
        var id: Int
        var heading: String?
        var items: [Item]
    }

    var title: String?
    var sections: [Section]

    init(title: String?, sections: [Section]) {
        self.title = title
        self.sections = sections
    }

    init(markdown: String) {
        var title: String?
        var sections: [Section] = []
        func appendItem(_ item: Item) {
            if sections.isEmpty { sections.append(Section(id: 0, heading: nil, items: [])) }
            sections[sections.count - 1].items.append(item)
        }
        for raw in markdown.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("# "), title == nil {
                title = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#") {
                let heading = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                sections.append(Section(id: sections.count, heading: heading, items: []))
            } else if let rest = Self.strip(line, prefixes: ["- [ ] ", "* [ ] "]) {
                appendItem(Item(text: rest, done: false))
            } else if let rest = Self.strip(line, prefixes: ["- [x] ", "- [X] ", "* [x] "]) {
                appendItem(Item(text: rest, done: true))
            } else if let rest = Self.strip(line, prefixes: ["- ", "* ", "• "]) {
                appendItem(Item(text: rest, done: nil))
            } else if let m = try? /^\d+[.)]\s+(.*)$/.wholeMatch(in: line) {
                appendItem(Item(text: String(m.1), done: nil))
            } else {
                appendItem(Item(text: line, done: nil))
            }
        }
        self.title = title
        self.sections = sections.filter { !$0.items.isEmpty }
    }

    /// Just the title, for list rows (reads only the first heading).
    static func title(in markdown: String) -> String? {
        markdown.split(separator: "\n").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("# ") }
            .map { String($0.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
    }

    private static func strip(_ line: String, prefixes: [String]) -> String? {
        prefixes.first { line.hasPrefix($0) }.map { String(line.dropFirst($0.count)) }
    }
}

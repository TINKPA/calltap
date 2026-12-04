import CallTapCore
import Foundation

/// A word or phrase from a recogniser with its own timing, the common shape
/// of `SpeechAnalyzer` attributed-string runs and `SFTranscriptionSegment`s.
struct TimedRun: Sendable, Equatable {
    /// Includes the run's leading space, if any, so runs concatenate as-is.
    var text: String
    /// Seconds from the start of the track; nil when the run carries no time.
    var start: Double?
    var end: Double?
    var confidence: Double?

    init(text: String, start: Double? = nil, end: Double? = nil, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

/// Turns recogniser runs into transcript-sized `Segment`s.
enum SegmentBuilder {
    /// Characters that end a sentence in the languages the engines cover.
    static let sentenceEnders: Set<Character> = [".", "?", "!", "。", "？", "！", "…", "‼", "⁇", "؟", "।"]
    /// Closing marks that may follow the ender: `."`, `?)`, `。」`.
    static let closers: Set<Character> = ["\"", "'", ")", "]", "”", "’", "」", "』", "）", "》"]
    /// A pause this long starts a new line even without punctuation, so an
    /// unpunctuated stretch does not become one minutes-long line.
    static let pauseSplitSeconds: Double = 1.5

    /// One segment covering all `runs`: trimmed text, the runs' time span
    /// (`fallback` where they carry none), mean confidence. Nil when empty.
    static func segment(from runs: [TimedRun], fallback: ClosedRange<Double>) -> Segment? {
        let text = runs.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let start = runs.compactMap(\.start).min() ?? fallback.lowerBound
        let end = max(start, runs.compactMap(\.end).max() ?? fallback.upperBound)
        let confidences = runs.compactMap(\.confidence)
        let confidence = confidences.isEmpty ? nil : Float(confidences.reduce(0, +) / Double(confidences.count))
        return Segment(start: start, end: end, text: text, confidence: confidence)
    }

    /// Splits `runs` after sentence-ending punctuation and at long pauses.
    static func sentences(from runs: [TimedRun], fallback: ClosedRange<Double>) -> [Segment] {
        var groups: [[TimedRun]] = []
        var current: [TimedRun] = []
        var lastEnd: Double?
        for run in runs {
            if let lastEnd, let start = run.start, start - lastEnd >= pauseSplitSeconds, !current.isEmpty {
                groups.append(current)
                current = []
            }
            current.append(run)
            lastEnd = run.end ?? lastEnd
            if endsSentence(run.text) {
                groups.append(current)
                current = []
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups.compactMap { segment(from: $0, fallback: fallback) }
    }

    static func endsSentence(_ text: String) -> Bool {
        var trimmed = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        while let last = trimmed.last, closers.contains(last) { trimmed = trimmed.dropLast() }
        return trimmed.last.map(sentenceEnders.contains) ?? false
    }

    /// Marks the recogniser returns as separate words that attach to the
    /// word before them ("12 %" → "12%").
    static let attachedMarks: Set<Character> = [".", ",", ";", ":", "!", "?", "%", ")", "]", "}", "”", "’",
                                                "…", "。", "，", "、", "？", "！", "：", "；", "）", "」"]

    /// Joins recognised words: a space between words, none between CJK
    /// characters or before closing punctuation.
    static func separator(between previous: String?, and next: String) -> String {
        guard let previous, let a = previous.last, let b = next.first else { return "" }
        if attachedMarks.contains(b) { return "" }
        return Tokenizer.isCJK(a) && Tokenizer.isCJK(b) ? "" : " "
    }
}

import CallTapCore
import Foundation

/// Interleaves the two tracks' segments into one transcript (§5.6).
public enum TranscriptMerger {
    /// A Me segment is echo when it overlaps a Them segment within this window…
    public static let echoWindowSeconds: Double = 1.5
    /// …and shares at least this fraction of its tokens.
    public static let echoTokenOverlap: Double = 0.8

    /// Trims text, drops empty segments, drops Me segments that are echo of
    /// the remote side (speakerphone: the mic re-captures Them), and
    /// interleaves by start time, Them first on ties.
    ///
    /// Echo test: the Me segment's normalised tokens (see `Tokenizer`) are
    /// matched one-for-one against the tokens of every Them segment whose
    /// time span, widened by `echoWindowSeconds` on each side, overlaps it.
    /// Pooling the nearby Them segments matters because the two recognisers
    /// cut sentences at different places. At least `echoTokenOverlap` of the
    /// Me tokens matched means echo.
    public static func merge(me: [Segment], them: [Segment]) -> Transcript {
        let theirs = clean(them)
        let tokenized = theirs.map { (segment: $0, tokens: Tokenizer.tokens($0.text)) }
        var dropped = 0
        let mine = clean(me).filter { segment in
            let echo = isEcho(segment, of: tokenized)
            if echo { dropped += 1 }
            return !echo
        }
        let theirLines: [Transcript.Line] = theirs.map { Transcript.Line(speaker: .them, segment: $0) }
        let myLines: [Transcript.Line] = mine.map { Transcript.Line(speaker: .me, segment: $0) }
        let lines: [Transcript.Line] = (theirLines + myLines)
            .enumerated()
            .sorted { (a, b) -> Bool in
                let aStart: Double = a.element.segment.start
                let bStart: Double = b.element.segment.start
                if aStart != bStart { return aStart < bStart }
                return a.offset < b.offset                  // Them first on ties, stable otherwise
            }
            .map(\.element)
        return Transcript(lines: lines, echoDropped: dropped)
    }

    /// `transcript.md` body.
    public static func markdown(_ t: Transcript, heading: String) -> String {
        var out = "## \(heading)\n\n"
        for line in t.lines {
            let who = line.speaker == .me ? "Me" : "Them"
            out += "**\(who)** [\(timestamp(line.segment.start))] \(line.segment.text)\n\n"
        }
        return out
    }

    /// The `transcript.md` heading, e.g. "14:03 · Zoom · 57 min": local
    /// start time (24-hour), app, duration rounded to minutes.
    public static func heading(startedAt: Date, app: String, duration: TimeInterval,
                               timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = calendar.dateComponents([.hour, .minute], from: startedAt)
        let clock = String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
        return "\(clock) · \(app) · \(durationLabel(duration))"
    }

    static func durationLabel(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return "<1 min" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }

    static func timestamp(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    private static func clean(_ segments: [Segment]) -> [Segment] {
        segments.compactMap { s in
            var s = s
            s.text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return s.text.isEmpty ? nil : s
        }
    }

    static func isEcho(_ me: Segment, of them: [(segment: Segment, tokens: [String])]) -> Bool {
        let mine = Tokenizer.tokens(me.text)
        guard !mine.isEmpty else { return false }
        var pool: [String: Int] = [:]
        for candidate in them
        where candidate.segment.start <= me.end + echoWindowSeconds
            && candidate.segment.end >= me.start - echoWindowSeconds {
            for token in candidate.tokens { pool[token, default: 0] += 1 }
        }
        guard !pool.isEmpty else { return false }
        var matched = 0
        for token in mine {
            if let count = pool[token], count > 0 {
                pool[token] = count - 1
                matched += 1
            }
        }
        // Division is correctly rounded, so an exact 4/5 compares equal to 0.8.
        return Double(matched) / Double(mine.count) >= echoTokenOverlap
    }
}

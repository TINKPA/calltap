import CallTapCore
import Foundation

/// Interleaves the two tracks' segments into one transcript (§5.6).
public enum TranscriptMerger {
    /// A Me segment is echo when it overlaps a Them segment within this window…
    public static let echoWindowSeconds: Double = 1.5
    /// …and shares at least this fraction of its tokens.
    public static let echoTokenOverlap: Double = 0.8

    /// Trims text, drops empty segments and interleaves by start time.
    /// Phase 2 adds echo suppression (speakerphone re-captures the remote side).
    public static func merge(me: [Segment], them: [Segment]) -> Transcript {
        func clean(_ segments: [Segment], _ speaker: Speaker) -> [Transcript.Line] {
            segments.compactMap { s in
                var s = s
                s.text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return s.text.isEmpty ? nil : Transcript.Line(speaker: speaker, segment: s)
            }
        }
        let lines = (clean(them, .them) + clean(me, .me)).enumerated().sorted { a, b in
            a.element.segment.start != b.element.segment.start
                ? a.element.segment.start < b.element.segment.start
                : a.offset < b.offset            // Them first on ties, stable otherwise
        }.map(\.element)
        return Transcript(lines: lines)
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

    static func timestamp(_ seconds: Double) -> String {
        let s = Int(max(0, seconds))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }
}

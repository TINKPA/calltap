import CallTapCore
@testable import Transcription
import Testing

@Test func mergeInterleavesAndDropsEmpty() {
    let t = TranscriptMerger.merge(
        me: [Segment(start: 5, end: 7, text: " hi "), Segment(start: 9, end: 9.5, text: "   ")],
        them: [Segment(start: 1, end: 4, text: "hello"), Segment(start: 5, end: 6, text: "same time")])
    #expect(t.lines.map(\.segment.text) == ["hello", "same time", "hi"])
    #expect(t.lines.map(\.speaker) == [.them, .them, .me])
}

@Test func markdownTimestamps() {
    let t = Transcript(lines: [.init(speaker: .me, segment: Segment(start: 3725, end: 3730, text: "ok"))])
    #expect(TranscriptMerger.markdown(t, heading: "x").contains("**Me** [01:02:05] ok"))
}

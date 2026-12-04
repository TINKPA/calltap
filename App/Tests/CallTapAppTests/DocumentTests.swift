import CallTapCore
import Testing
import Transcription
@testable import CallTapApp

@Suite struct DocumentTests {
    @Test func transcriptRoundTripsTheMergerFormat() {
        let t = Transcript(lines: [
            .init(speaker: .them, segment: Segment(start: 4, end: 6, text: "Hello there")),
            .init(speaker: .me, segment: Segment(start: 3725, end: 3730, text: "你好")),
        ])
        let doc = TranscriptDocument(markdown: TranscriptMerger.markdown(t, heading: "14:03 · Zoom · 57 min"))
        #expect(doc.lines.count == 2)
        #expect(doc.lines[0].speaker == .them)
        #expect(doc.lines[0].start == 4)
        #expect(doc.lines[1].speaker == .me)
        #expect(doc.lines[1].start == 3725)
        #expect(doc.lines[1].text == "你好")
    }

    @Test func transcriptContinuationLinesJoinThePrevious() {
        let doc = TranscriptDocument(markdown: "## h\n\n**Me** [00:00:01] one\nmore\n\n**Them** [00:00:05] two")
        #expect(doc.lines.map(\.text) == ["one\nmore", "two"])
    }

    @Test func activeLineFollowsPlayback() {
        let doc = TranscriptDocument(markdown: "**Me** [00:00:01] a\n**Them** [00:00:05] b")
        #expect(doc.lineID(at: 0) == nil)
        #expect(doc.lineID(at: 2) == 0)
        #expect(doc.lineID(at: 4.9) == 1)
        #expect(doc.lineID(at: 100) == 1)
    }

    @Test func summarySections() {
        let doc = SummaryDocument(markdown: """
        # Budget review
        ## Key points
        - one
        * two
        1. three
        ## Action items
        - [ ] open
        - [x] done
        Loose paragraph
        """)
        #expect(doc.title == "Budget review")
        #expect(doc.sections.count == 2)
        #expect(doc.sections[0].heading == "Key points")
        #expect(doc.sections[0].items.map(\.text) == ["one", "two", "three"])
        #expect(doc.sections[1].items.map(\.done) == [false, true, nil])
    }

    @Test func summaryWithoutHeadingsStillShows() {
        let doc = SummaryDocument(markdown: "- just a bullet")
        #expect(doc.title == nil)
        #expect(doc.sections.first?.items.first?.text == "just a bullet")
        #expect(SummaryDocument.title(in: "\n# T \n- x") == "T")
        #expect(SummaryDocument.title(in: "- x") == nil)
    }
}

import CallTapCore
import Foundation
@testable import Transcription
import Testing

private func seg(_ start: Double, _ end: Double, _ text: String) -> Segment {
    Segment(start: start, end: end, text: text)
}

@Test func mergeInterleavesAndDropsEmpty() {
    let t = TranscriptMerger.merge(
        me: [seg(5, 7, " hi "), seg(9, 9.5, "   ")],
        them: [seg(1, 4, "hello"), seg(5, 6, "same time")])
    #expect(t.lines.map(\.segment.text) == ["hello", "same time", "hi"])
    #expect(t.lines.map(\.speaker) == [.them, .them, .me])
    #expect(t.echoDropped == 0)
}

@Test func mergeOfNothingIsEmpty() {
    #expect(TranscriptMerger.merge(me: [], them: []) == Transcript(lines: []))
    let onlyBlank = TranscriptMerger.merge(me: [seg(0, 1, "\n ")], them: [seg(0, 1, "")])
    #expect(onlyBlank.lines.isEmpty)
    #expect(onlyBlank.echoDropped == 0)
}

@Test func tiesPutThemFirstAndKeepTrackOrder() {
    let t = TranscriptMerger.merge(
        me: [seg(2, 3, "me one"), seg(2, 4, "me two")],
        them: [seg(2, 5, "them one"), seg(2, 2.5, "them two")])
    #expect(t.lines.map(\.segment.text) == ["them one", "them two", "me one", "me two"])
}

@Test func echoOfRemoteSideIsDropped() {
    let them = [seg(10, 14, "We are about twelve percent over on travel.")]
    // Speakerphone: the mic hears the same sentence, recognised slightly differently and later.
    let me = [seg(11.2, 15, "we're about twelve percent over on travel"),
              seg(20, 22, "Let's cut the Denver trip then.")]
    let t = TranscriptMerger.merge(me: me, them: them)
    #expect(t.echoDropped == 1)
    #expect(t.lines.map(\.speaker) == [.them, .me])
    #expect(t.lines.last?.segment.text == "Let's cut the Denver trip then.")
}

@Test func echoNeedsEightyPercentOfTokens() {
    let them = [seg(0, 3, "one two three four five")]
    // 4 of 5 tokens shared: exactly 80 %, dropped.
    #expect(TranscriptMerger.merge(me: [seg(0, 3, "one two three four six")], them: them).echoDropped == 1)
    // 3 of 5: kept.
    #expect(TranscriptMerger.merge(me: [seg(0, 3, "one two three six seven")], them: them).echoDropped == 0)
    // Matching is one-for-one: repeating a word does not count twice.
    #expect(TranscriptMerger.merge(me: [seg(0, 3, "one one one one two")], them: them).echoDropped == 0)
}

@Test func echoWindowIsOnePointFiveSeconds() {
    let them = [seg(10, 12, "see you on Friday")]
    // Starts 1.5 s after Them ended: still inside the window.
    #expect(TranscriptMerger.merge(me: [seg(13.5, 15, "see you on Friday")], them: them).echoDropped == 1)
    // Ends 1.5 s before Them started: inside.
    #expect(TranscriptMerger.merge(me: [seg(6, 8.5, "see you on Friday")], them: them).echoDropped == 1)
    // 1.6 s after: a real repeat by the user, kept.
    #expect(TranscriptMerger.merge(me: [seg(13.6, 15, "see you on Friday")], them: them).echoDropped == 0)
    #expect(TranscriptMerger.merge(me: [seg(6, 8.4, "see you on Friday")], them: them).echoDropped == 0)
}

@Test func echoPoolsNeighbouringThemSegments() {
    // The two recognisers cut sentences differently: one Me line spans two Them lines.
    let them = [seg(0, 2, "Can you send me"), seg(2.1, 4, "the revised numbers?")]
    let t = TranscriptMerger.merge(me: [seg(0.4, 4.2, "can you send me the revised numbers")], them: them)
    #expect(t.echoDropped == 1)
    #expect(t.lines.count == 2)
}

@Test func echoIgnoresCaseWidthDiacriticsAndPunctuation() {
    let them = [seg(0, 2, "Café, OK? Ｚｏｏｍ!")]
    #expect(TranscriptMerger.merge(me: [seg(0, 2, "cafe ok zoom")], them: them).echoDropped == 1)
}

@Test func cjkEchoIsTokenizedPerCharacter() {
    let them = [seg(0, 3, "我们下周五开会，记得带上预算表。")]
    // Different punctuation and one wrong character out of 14: still echo.
    #expect(TranscriptMerger.merge(me: [seg(0.5, 3.4, "我们下周五开会 记得带上预算标")], them: them).echoDropped == 1)
    // A genuine reply sharing a few characters is kept.
    #expect(TranscriptMerger.merge(me: [seg(3, 4, "好的，我会带上")], them: them).echoDropped == 0)
}

@Test func mixedScriptTokens() {
    #expect(Tokenizer.tokens("用Zoom开会 at 3pm") == ["用", "zoom", "开", "会", "at", "3pm"])
    #expect(Tokenizer.tokens("…!?") == [])
}

@Test func punctuationOnlyMeSegmentIsNeverEcho() {
    let t = TranscriptMerger.merge(me: [seg(0, 1, "…")], them: [seg(0, 1, "…")])
    #expect(t.echoDropped == 0)
    #expect(t.lines.count == 2)
}

@Test func themIsNeverDroppedAndMeWithoutNearbyThemIsKept() {
    let t = TranscriptMerger.merge(me: [seg(100, 101, "hello there")], them: [seg(0, 1, "hello there")])
    #expect(t.echoDropped == 0)
    #expect(t.lines.count == 2)
}

@Test func markdownTimestamps() {
    let t = Transcript(lines: [.init(speaker: .me, segment: seg(3725, 3730, "ok"))])
    #expect(TranscriptMerger.markdown(t, heading: "x").contains("**Me** [01:02:05] ok"))
}

@Test func markdownMatchesSpecLayout() {
    let t = TranscriptMerger.merge(me: [seg(9, 10, "Hi.")], them: [seg(4, 6, "Hello?")])
    let md = TranscriptMerger.markdown(t, heading: "14:03 · Zoom · 57 min")
    #expect(md == "## 14:03 · Zoom · 57 min\n\n**Them** [00:00:04] Hello?\n\n**Me** [00:00:09] Hi.\n\n")
}

@Test func headingFormat() throws {
    let utc = try #require(TimeZone(identifier: "UTC"))
    let start = Date(timeIntervalSince1970: 14 * 3600 + 3 * 60)
    #expect(TranscriptMerger.heading(startedAt: start, app: "Zoom", duration: 57 * 60 + 10, timeZone: utc)
            == "14:03 · Zoom · 57 min")
    #expect(TranscriptMerger.heading(startedAt: start, app: "FaceTime", duration: 42, timeZone: utc)
            == "14:03 · FaceTime · <1 min")
    #expect(TranscriptMerger.heading(startedAt: start, app: "Teams", duration: 3600 + 5 * 60, timeZone: utc)
            == "14:03 · Teams · 1 h 5 min")
}

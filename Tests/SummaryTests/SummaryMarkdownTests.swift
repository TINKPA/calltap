import CallTapCore
import Foundation
import Summary
import Testing

@Test func markdownLayout() {
    let summary = SessionSummary(title: "Budget review", bullets: ["Moved to Friday", "Sheet is shared"],
                                 actionItems: ["Me: send the invite", "Book a room"])
    #expect(summary.markdown == """
        # Budget review

        ## Key points

        - Moved to Friday
        - Sheet is shared

        ## Action items

        - [ ] Me: send the invite
        - [ ] Book a room

        """)
}

@Test func markdownWithoutActionItemsOmitsTheSection() {
    let md = SessionSummary(title: "Catch-up", bullets: ["All good"], actionItems: []).markdown
    #expect(!md.contains("Action items"))
}

@Test func markdownKeepsEachItemOnOneLine() {
    let md = SessionSummary(title: "A\ntitle", bullets: ["two\nlines  here"], actionItems: []).markdown
    #expect(md.hasPrefix("# A title\n"))
    #expect(md.contains("- two lines here\n"))
}

@Test func markdownRoundTrip() throws {
    let summary = SessionSummary(title: "课程安排会议准备", bullets: ["周一上午十点开会", "预算表在共享文件夹"],
                                 actionItems: ["Me: 今晚把文件发给王老师"])
    #expect(SessionSummary(markdown: summary.markdown) == summary)

    let edited = summary.markdown.replacingOccurrences(of: "- [ ] Me:", with: "- [x] Me:")
    #expect(SessionSummary(markdown: edited)?.actionItems == ["Me: 今晚把文件发给王老师"])
    #expect(SessionSummary(markdown: "no heading here") == nil)
}

@Test func normalizationCleansModelOutput() {
    let raw = SessionSummary(
        title: "  \"Planning the quarterly budget review meeting with the finance team next week.\" ",
        bullets: ["- one", "1. two", "• three", "one", "", "four", "five", "six", "seven", "eight"],
        actionItems: ["* Me: send deck", "Me: send deck", "   "])
    let clean = raw.normalized()
    #expect(clean.title == "Planning the quarterly budget review meeting with the")
    #expect(clean.bullets == ["one", "two", "three", "four", "five", "six", "seven"])
    #expect(clean.actionItems == ["Me: send deck"])
}

@Test func normalizationLimitsCJKTitlesByWords() {
    let title = SessionSummary(title: "关于下周一上午十点在三楼会议室讨论第四季度预算和招聘计划的会议安排。", bullets: [],
                               actionItems: []).normalized().title
    #expect(title.count < 30)
    #expect(!title.hasSuffix("。"))
    #expect(SessionSummary(title: "  ", bullets: [], actionItems: []).normalized().title == "Untitled call")
}

@Test func markdownHeadingsFollowTheSummaryLanguage() throws {
    let summary = SessionSummary(title: "课程安排", bullets: ["周一上午十点开会"], actionItems: ["Me: 发文件"])
    let md = summary.markdown(in: Locale.Language(identifier: "zh-Hans"))
    #expect(md.contains("## 要点\n"))
    #expect(md.contains("## 待办事项\n"))
    #expect(SessionSummary(markdown: md) == summary, "Chinese headings read back")
    #expect(summary.markdown(in: Locale.Language(identifier: "en")) == summary.markdown)
}

@Test func summaryLanguageComesFromTheTranscriptText() {
    func transcript(_ texts: [String]) -> Transcript {
        Transcript(lines: texts.enumerated().map {
            Transcript.Line(speaker: .them, segment: Segment(start: Double($0.offset), end: Double($0.offset) + 1,
                                                            text: $0.element))
        })
    }
    let chinese = transcript(["我们下周一上午十点在三楼会议室开会。", "好的，我会把预算表发给财务部。"])
    #expect(SessionSummary.language(of: chinese, fallback: Locale(identifier: "en-US")).languageCode == "zh")
    let english = transcript(["Please send the revised spreadsheet to the finance team by Friday afternoon."])
    #expect(SessionSummary.language(of: english, fallback: Locale(identifier: "zh-CN")).languageCode == "en")
    #expect(SessionSummary.language(of: transcript([]), fallback: Locale(identifier: "zh-CN")).languageCode == "zh")
}

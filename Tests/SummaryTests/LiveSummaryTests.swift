import CallTapCore
import Foundation
import Summary
import Testing

/// Runs the real on-device model. Off by default (CI has no Apple Intelligence);
/// run with `CALLTAP_LIVE_SUMMARY=1 swift test --filter LiveSummary`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CALLTAP_LIVE_SUMMARY"] == "1"))
func liveBilingualSummary() async throws {
    let summarizer = FoundationModelsSummarizer()
    let availability = await summarizer.availability()
    print("availability:", availability)
    guard availability == .ready else { return }

    let utterances: [(Speaker, String)] = [
        (.them, "喂，你好，我们下周一上午十点开会讨论第四季度的预算。"),
        (.me, "好的，没问题。我需要准备什么？"),
        (.them, "你把上次的会议记录带上，还有招聘计划的初稿。"),
        (.me, "OK, I'll also bring the hiring plan draft. Should I invite Lisa from finance?"),
        (.them, "可以，叫上 Lisa。另外预算表我今晚发到你的邮箱。"),
        (.me, "好，那我明天中午之前把会议邀请发出去。"),
        (.them, "行，那就这么定了，周一见。"),
    ]
    let transcript = Transcript(lines: utterances.enumerated().map { i, u in
        Transcript.Line(speaker: u.0, segment: Segment(start: Double(i) * 6, end: Double(i) * 6 + 5, text: u.1))
    })
    let clock = ContinuousClock()
    let start = clock.now
    let summary = try await summarizer.summarize(transcript, locale: Locale(identifier: "zh-CN"))
    print("live summary in \(clock.now - start):\n\(summary.markdown)")
    #expect(!summary.title.isEmpty)
    #expect((1...SessionSummary.maxBullets).contains(summary.bullets.count))
}

/// A transcript longer than the context window, so the real model goes through map-reduce.
@Test(.enabled(if: ProcessInfo.processInfo.environment["CALLTAP_LIVE_SUMMARY"] == "1"))
func liveLongTranscriptMapReduce() async throws {
    let summarizer = FoundationModelsSummarizer()
    guard await summarizer.availability() == .ready else { return }
    let cities = ["Lyon", "Osaka", "Denver", "Porto", "Busan", "Leeds", "Perth", "Graz"]
    let lines = (0..<400).map { i in
        Transcript.Line(speaker: i.isMultiple(of: 2) ? .them : .me, segment: Segment(
            start: Double(i) * 8, end: Double(i) * 8 + 7,
            text: "For the \(cities[i % cities.count]) warehouse, shipment \(i) of office chairs arrives on day \(i % 28 + 1), "
                + "and the inspection is handled by team \(i % 5 + 1)."))
    }
    let clock = ContinuousClock()
    let start = clock.now
    let summary = try await summarizer.summarize(Transcript(lines: lines), locale: Locale(identifier: "en-US"))
    print("live long summary in \(clock.now - start):\n\(summary.markdown)")
    #expect(!summary.title.isEmpty)
}

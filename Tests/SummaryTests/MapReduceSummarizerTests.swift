import CallTapCore
import Foundation
@testable import Summary
import Testing

/// A stand-in model: counts tokens with the estimate, records every prompt,
/// and can pretend its real window is smaller than it claims.
private actor FakeModel: SummaryLanguageModel {
    let context: Int
    let overhead: Int
    /// Prompts above this many tokens fail with `contextSizeExceeded`.
    let hardLimit: Int
    let supported: Bool
    private(set) var prompts: [String] = []

    init(context: Int = 4096, overhead: Int = 300, hardLimit: Int = .max, supported: Bool = true) {
        self.context = context
        self.overhead = overhead
        self.hardLimit = hardLimit
        self.supported = supported
    }

    func contextSize() -> Int { context }
    func fixedOverheadTokens() -> Int { overhead }
    func tokenCount(_ prompt: String) -> Int { FoundationModelsSummarizer.estimateTokens(prompt) }
    func supports(_ language: Locale.Language) -> Bool { supported }

    func generate(prompt: String) throws -> SessionSummary {
        guard tokenCount(prompt) <= hardLimit else { throw SummaryModelError.contextSizeExceeded }
        prompts.append(prompt)
        let n = prompts.count
        return SessionSummary(title: "Summary \(n).", bullets: ["- point \(n)", "point \(n)", "other \(n)"],
                              actionItems: ["Me: follow up \(n)"])
    }

    /// Prompts of the map step, i.e. those that carry transcript lines.
    var mapPrompts: [String] { prompts.filter { !$0.hasPrefix("Below are summaries") } }
}

private func transcript(_ texts: [String]) -> Transcript {
    Transcript(lines: texts.enumerated().map { i, text in
        Transcript.Line(speaker: i.isMultiple(of: 2) ? .them : .me,
                        segment: Segment(start: Double(i) * 5, end: Double(i) * 5 + 4, text: text))
    })
}

/// Sentences numbered so tests can check every one reached the model exactly once, in order.
private func numberedSentences(_ count: Int) -> [String] {
    (0..<count).map { "Sentence \($0) talks about the quarterly plan and who reviews the budget draft next week." }
}

private func transcriptLines(in prompts: [String]) -> [String] {
    prompts.flatMap { $0.split(separator: "\n").filter { $0.hasPrefix("Me: ") || $0.hasPrefix("Them: ") } }
        .map(String.init)
}

@Test func tokenEstimate() {
    #expect(FoundationModelsSummarizer.estimateTokens("") == 0)
    #expect(FoundationModelsSummarizer.estimateTokens("你好世界") == 3)          // 4 × 0.6 = 2.4 → 3
    #expect(FoundationModelsSummarizer.estimateTokens("hello there world") == 5) // 3 × 1.4 = 4.2 → 5
    #expect(FoundationModelsSummarizer.estimateTokens("我们 meet 明天") == 4)     // 4 × 0.6 + 1 × 1.4 = 3.8 → 4
    // Kana, Hangul and non-ASCII words are not free.
    #expect(FoundationModelsSummarizer.estimateTokens("こんにちは") == 3)        // 5 × 0.6 = 3
    #expect(FoundationModelsSummarizer.estimateTokens("안녕하세요") == 3)        // 5 × 0.6 = 3
    #expect(FoundationModelsSummarizer.estimateTokens("Xin chào Việt Nam") == 6) // 4 × 1.4 = 5.6 → 6
    #expect(FoundationModelsSummarizer.estimateTokens("Привет, мир") == 3)      // 2 × 1.4 = 2.8 → 3
}

@Test func shortTranscriptIsOneRequest() async throws {
    let model = FakeModel()
    let summary = try await MapReduceSummarizer(model: model)
        .summarize(transcript(["Can we move the review to Friday?", "Yes, I'll send a new invite."]),
                   locale: Locale(identifier: "en-US"))
    let prompts = await model.prompts
    #expect(prompts.count == 1)
    #expect(prompts[0].hasPrefix("Here is the transcript of a call. Write the summary in English."))
    #expect(prompts[0].contains("Them: Can we move the review to Friday?\nMe: Yes, I'll send a new invite."))
    // Normalized: trailing full stop gone, list marker stripped, duplicate dropped.
    #expect(summary == SessionSummary(title: "Summary 1", bullets: ["point 1", "other 1"], actionItems: ["Me: follow up 1"]))
}

@Test func emptyTranscriptThrows() async {
    await #expect(throws: SummaryError.emptyTranscript) {
        try await MapReduceSummarizer(model: FakeModel()).summarize(transcript(["  ", ""]), locale: .current)
    }
}

@Test func tooSmallContextThrows() async {
    await #expect(throws: SummaryError.contextTooSmall) {
        try await MapReduceSummarizer(model: FakeModel(context: 1800, overhead: 300))
            .summarize(transcript(["hello"]), locale: .current)
    }
}

@Test func longTranscriptIsChunkedWithinBudgetAndReduced() async throws {
    let model = FakeModel(context: 2400, overhead: 300) // 600-token prompts
    let sentences = numberedSentences(200)
    let summary = try await MapReduceSummarizer(model: model).summarize(transcript(sentences), locale: Locale(identifier: "en-US"))

    let maps = await model.mapPrompts
    let all = await model.prompts
    #expect(maps.count > 1)
    #expect(all.count > maps.count, "partial summaries are combined")
    for prompt in all { #expect(FoundationModelsSummarizer.estimateTokens(prompt) <= 600) }
    #expect(maps[0].hasPrefix("Here is part 1 of \(maps.count) of a call transcript."))
    #expect(transcriptLines(in: maps).map { String($0.drop { $0 != " " }.dropFirst()) } == sentences)
    #expect(all.last?.hasPrefix("Below are summaries of consecutive parts of one call") == true)
    #expect(summary.title == "Summary \(all.count)")
}

@Test func manyPartsAreReducedInSeveralRounds() async throws {
    // A budget that holds only a few partial summaries per combine request.
    let model = FakeModel(context: 1500 + 300 + 130, overhead: 300)
    _ = try await MapReduceSummarizer(model: model).summarize(transcript(numberedSentences(120)), locale: .current)
    let combines = await model.prompts.filter { $0.hasPrefix("Below are summaries") }
    #expect(combines.count > 1)
    for prompt in await model.prompts { #expect(FoundationModelsSummarizer.estimateTokens(prompt) <= 130) }
}

@Test func contextExceededSplitsAndRetries() async throws {
    // The model claims 600 prompt tokens but really only takes 250: every first
    // attempt fails and is halved until the pieces fit.
    let model = FakeModel(context: 2400, overhead: 300, hardLimit: 250)
    let sentences = numberedSentences(60)
    _ = try await MapReduceSummarizer(model: model).summarize(transcript(sentences), locale: .current)
    let maps = await model.mapPrompts
    #expect(transcriptLines(in: maps).map { String($0.drop { $0 != " " }.dropFirst()) } == sentences)
    for prompt in await model.prompts { #expect(FoundationModelsSummarizer.estimateTokens(prompt) <= 250) }
}

@Test func oneHugeLineIsSplitInsideTheText() async throws {
    let model = FakeModel(context: 2000, overhead: 300) // 200-token prompts
    let monologue = (0..<120).map { "Point \($0) is about shipping." }.joined(separator: " ")
    _ = try await MapReduceSummarizer(model: model).summarize(transcript([monologue]), locale: .current)
    let maps = await model.mapPrompts
    #expect(maps.count > 1)
    let rejoined = transcriptLines(in: maps).map { $0.replacingOccurrences(of: "Them: ", with: "") }.joined(separator: " ")
    #expect(rejoined == monologue)
}

@Test func unsplittableOversizedInputThrows() async {
    let model = FakeModel(context: 2000, overhead: 300, hardLimit: 5)
    await #expect(throws: SummaryError.contextTooSmall) {
        try await MapReduceSummarizer(model: model).summarize(transcript(["Hello there, how are you doing today?"]),
                                                              locale: .current)
    }
}

@Test func answersInTheTranscriptsMainLanguage() async throws {
    let model = FakeModel()
    let lines = [
        "我们下周一开会讨论预算，你把上次的会议记录带上。",
        "好的，我今晚把文件发到你的邮箱，顺便抄送王老师。",
        "The budget sheet is in the shared folder.",
        "那我们就这么定了，周一上午十点见。",
    ]
    _ = try await MapReduceSummarizer(model: model).summarize(transcript(lines), locale: Locale(identifier: "en-US"))
    let prompt = try #require(await model.prompts.first)
    #expect(prompt.contains("The speakers mix Simplified Chinese and English; write the summary in Simplified Chinese"))
}

@Test func unsupportedLanguageFallsBackToEnglish() async throws {
    let model = FakeModel(supported: false)
    _ = try await MapReduceSummarizer(model: model)
        .summarize(transcript(["Bonjour, on se voit demain à dix heures pour le budget."]), locale: .current)
    #expect(await model.prompts.first?.contains("Write the summary in English.") == true)
}

@Test func languageNames() {
    #expect(LanguageDirective.name(of: Locale.Language(identifier: "en-US")) == "English")
    #expect(LanguageDirective.name(of: Locale.Language(identifier: "zh-Hant-TW")) == "Traditional Chinese")
    #expect(LanguageDirective.name(of: Locale.Language(identifier: "zh-CN")) == "Simplified Chinese")
}

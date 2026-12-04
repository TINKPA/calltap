import CallTapCore
import Foundation
import NaturalLanguage

/// The words sent to the model. Kept in one place so the Foundation Models
/// engine, the token budget and the tests all see the same text.
enum SummaryPrompt {
    /// Session instructions, identical for every request so their token cost
    /// is measured once (`SummaryLanguageModel.fixedOverheadTokens`).
    static let instructions = """
        You summarize recorded calls for the person who recorded them. \
        In transcripts, "Me" is that person and "Them" is the other side. \
        Write a short title (at most 8 words) naming the topic, then 3 to 7 key points: \
        decisions, dates, times, numbers and facts that were agreed or stated. \
        Then list every action item, from either side: anything someone said they will do \
        or was asked to do. Give the owner ("Me", "Them" or a name) when the call makes it clear. \
        Use only what the transcript says; do not invent facts, names, dates or numbers.
        """

    /// The labels lines start with; a line split in two keeps its label on both halves.
    static let speakerLabels = ["Me: ", "Them: "]

    /// One transcript line per segment, e.g. `Them: Can we move it to Friday?`.
    /// Timestamps are left out: they cost tokens and add nothing to a summary.
    static func lines(of transcript: Transcript) -> [String] {
        transcript.lines.compactMap { line in
            let text = line.segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return (line.speaker == .me ? speakerLabels[0] : speakerLabels[1]) + text
        }
    }

    /// Prompt for one chunk of transcript (the "map" step).
    static func part(_ lines: [String], index: Int, of count: Int, language: LanguageDirective) -> String {
        let scope = count == 1
            ? "Here is the transcript of a call."
            : "Here is part \(index + 1) of \(count) of a call transcript. Summarize only this part."
        return """
            \(scope) \(language.sentence)

            \(lines.joined(separator: "\n"))
            """
    }

    /// Prompt that folds the summaries of consecutive parts into one (the "reduce" step).
    static func combine(_ parts: [String], language: LanguageDirective) -> String {
        """
        Below are summaries of consecutive parts of one call, in order. \
        Combine them into one summary of the whole call: merge repeated points, \
        keep every distinct action item. \(language.sentence)

        \(parts.joined(separator: "\n\n"))
        """
    }

    /// A partial summary as plain text, the input of the reduce step.
    static func render(part summary: SessionSummary, number: Int) -> String {
        var out = "Part \(number): \(summary.title)\nKey points:\n"
        out += summary.bullets.map { "- \($0)" }.joined(separator: "\n")
        if !summary.actionItems.isEmpty {
            out += "\nAction items:\n" + summary.actionItems.map { "- \($0)" }.joined(separator: "\n")
        }
        return out
    }
}

/// Which language the summary is written in, and how to tell the model.
///
/// There is no spoken-language ID in the transcriber, so the language is
/// detected from the transcript text; the transcription locale is the fallback.
struct LanguageDirective: Sendable, Equatable {
    /// The language to write in, e.g. "zh-Hans".
    var language: Locale.Language
    /// A second language the call clearly also uses, if any.
    var alsoSpoken: Locale.Language?

    /// Share of the speech a second language needs before the prompt mentions it.
    static let secondLanguageShare = 0.15

    /// Classifies each utterance on its own and weighs it by its token estimate,
    /// so a call that switches language between sentences is seen as bilingual
    /// rather than averaged into one guess.
    static func detect(in utterances: [String], fallback: Locale) -> LanguageDirective {
        let recognizer = NLLanguageRecognizer()
        var weights: [NLLanguage: Double] = [:]
        for text in utterances {
            recognizer.reset()
            recognizer.processString(text)
            guard let language = recognizer.dominantLanguage, language != .undetermined else { continue }
            weights[language, default: 0] += Double(FoundationModelsSummarizer.estimateTokens(text))
        }
        let total = weights.values.reduce(0, +)
        let ranked = weights.filter { $0.value > 0 }.sorted { $0.value > $1.value }
        guard let first = ranked.first else {
            return LanguageDirective(language: fallback.language, alsoSpoken: nil)
        }
        let second = ranked.dropFirst().first { $0.value / total >= secondLanguageShare }
        return LanguageDirective(language: Locale.Language(identifier: first.key.rawValue),
                                 alsoSpoken: second.map { Locale.Language(identifier: $0.key.rawValue) })
    }

    /// English name the model understands, e.g. "Simplified Chinese".
    /// Chinese keeps its script so the model does not switch between Simplified and Traditional.
    static func name(of language: Locale.Language) -> String {
        guard let code = language.languageCode?.identifier else { return language.minimalIdentifier }
        if code == "zh" {
            let script = Locale.Language(identifier: language.maximalIdentifier).script
            return script == .hanTraditional ? "Traditional Chinese" : "Simplified Chinese"
        }
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    var sentence: String {
        let main = Self.name(of: language)
        guard let other = alsoSpoken, other.languageCode != language.languageCode else {
            return "Write the summary in \(main)."
        }
        return "The speakers mix \(main) and \(Self.name(of: other)); write the summary in \(main), "
            + "keeping names and terms as they were spoken."
    }
}

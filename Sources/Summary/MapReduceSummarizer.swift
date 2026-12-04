import CallTapCore
import Foundation

/// Summarizes a transcript of any length with a model whose context window is
/// small (4096 tokens on macOS 26): split the transcript into chunks that fit,
/// summarize each ("map"), then fold the partial summaries into one ("reduce").
///
/// Chunks are packed with the cheap estimate, then measured with the model's
/// own count and halved until they fit. If the model still reports the context
/// exceeded, the chunk is halved again and retried, so an estimate that is off
/// costs a retry, never a failed summary.
public struct MapReduceSummarizer<Model: SummaryLanguageModel>: Summarizer {
    public let model: Model
    /// Tokens left free in every request for the model's answer.
    public let outputReserveTokens: Int

    /// Smallest prompt budget worth trying; below it the window is unusable.
    static var minimumBudget: Int { 128 }
    /// Share of the budget the estimate-based packing aims for, so that the
    /// exact count rarely finds a chunk too big and has to halve it.
    static var packingFill: Double { 0.9 }

    public init(model: Model, outputReserveTokens: Int = FoundationModelsSummarizer.outputReserveTokens) {
        self.model = model
        self.outputReserveTokens = outputReserveTokens
    }

    public func availability() async -> Availability { .ready }

    public func summarize(_ transcript: Transcript, locale: Locale) async throws -> SessionSummary {
        let lines = SummaryPrompt.lines(of: transcript)
        guard !lines.isEmpty else { throw SummaryError.emptyTranscript }

        var language = LanguageDirective.detect(in: transcript.lines.map(\.segment.text), fallback: locale)
        if await !model.supports(language.language) {
            language = LanguageDirective(language: Locale.Language(identifier: "en"), alsoSpoken: nil)
        }

        let budget = try await promptBudget()
        let frame = await model.tokenCount(Self.measuringPrompt([], language: language))
        let packed = pack(lines, budget: Int(Double(budget - frame) * Self.packingFill))
        let chunks = try await fit(packed, budget: budget, language: language)
        Log.summary.info("summarizing \(lines.count) lines in \(chunks.count) chunks, budget \(budget) tokens")
        var parts: [SessionSummary] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            parts += try await generate(chunk) { SummaryPrompt.part($0, index: index, of: chunks.count, language: language) }
        }
        return try await reduce(parts, budget: budget, language: language).normalized()
    }

    /// Tokens available for the prompt text in each request.
    func promptBudget() async throws -> Int {
        let budget = await model.contextSize() - model.fixedOverheadTokens() - outputReserveTokens
        guard budget >= Self.minimumBudget else { throw SummaryError.contextTooSmall }
        return budget
    }

    // MARK: Chunking

    /// Greedy packing by estimate. Over-long single lines become their own chunk;
    /// `fit` splits them further once the real count is known.
    func pack(_ lines: [String], budget: Int) -> [[String]] {
        var chunks: [[String]] = []
        var current: [String] = []
        var used = 0
        for line in lines {
            let cost = FoundationModelsSummarizer.estimateTokens(line) + 1
            if !current.isEmpty && used + cost > budget {
                chunks.append(current)
                current = []
                used = 0
            }
            current.append(line)
            used += cost
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Measures each chunk as a full prompt and halves the ones that do not fit.
    func fit(_ chunks: [[String]], budget: Int, language: LanguageDirective) async throws -> [[String]] {
        var fitted: [[String]] = []
        for chunk in chunks {
            if await model.tokenCount(Self.measuringPrompt(chunk, language: language)) <= budget {
                fitted.append(chunk)
            } else {
                let (a, b) = try Self.halve(chunk)
                fitted += try await fit([a, b], budget: budget, language: language)
            }
        }
        return fitted
    }

    /// The map prompt for `chunk` with the longest framing it can get: the final
    /// number of parts is not known while chunking, so assume a three-digit one.
    static func measuringPrompt(_ chunk: [String], language: LanguageDirective) -> String {
        SummaryPrompt.part(chunk, index: 998, of: 999, language: language)
    }

    /// Splits a chunk in two: between lines when it has several, inside the
    /// text when it is one long line.
    static func halve(_ chunk: [String]) throws -> ([String], [String]) {
        if chunk.count > 1 {
            let mid = chunk.count / 2
            return (Array(chunk[..<mid]), Array(chunk[mid...]))
        }
        guard let line = chunk.first, let (a, b) = halve(line) else { throw SummaryError.contextTooSmall }
        return ([a], [b])
    }

    /// Splits one long line near its middle, preferring a sentence end, then a space.
    /// Both halves keep the speaker label. Returns nil when the text is too short to split.
    static func halve(_ line: String) -> (String, String)? {
        let label = SummaryPrompt.speakerLabels.first { line.hasPrefix($0) } ?? ""
        let text = line.dropFirst(label.count)
        guard text.count >= 16 else { return nil }
        let middle = text.index(text.startIndex, offsetBy: text.count / 2)
        let window = text.index(middle, offsetBy: -text.count / 4)..<text.index(middle, offsetBy: text.count / 4)
        let sentenceEnds: Set<Character> = [".", "!", "?", "。", "！", "？", "；", ";"]
        let cut = text[window].lastIndex { sentenceEnds.contains($0) }.map { text.index(after: $0) }
            ?? text[window].lastIndex(where: \.isWhitespace)
            ?? middle
        let head = text[..<cut].trimmingCharacters(in: .whitespaces)
        let tail = text[cut...].trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, !tail.isEmpty else { return nil }
        return (label + head, label + tail)
    }

    // MARK: Generation

    /// Generates from `pieces`, halving and retrying while the model reports the
    /// context exceeded. Returns one summary per piece that finally fit.
    func generate(_ pieces: [String], prompt: ([String]) -> String) async throws -> [SessionSummary] {
        do {
            return [try await model.generate(prompt: prompt(pieces))]
        } catch SummaryModelError.contextSizeExceeded {
            let (a, b) = try Self.halve(pieces)
            return try await generate(a, prompt: prompt) + generate(b, prompt: prompt)
        }
    }

    /// Folds partial summaries into one, in as many rounds as the budget needs.
    func reduce(_ parts: [SessionSummary], budget: Int, language: LanguageDirective) async throws -> SessionSummary {
        guard parts.count > 1 else {
            guard let only = parts.first else { throw SummaryError.emptyTranscript }
            return only
        }
        let rendered = parts.enumerated().map { SummaryPrompt.render(part: $1, number: $0 + 1) }

        // Consecutive runs of partial summaries whose combine prompt fits; a run always takes at least two.
        var groups: [Range<Int>] = []
        var start = 0
        for next in rendered.indices where next - start >= 2 {
            let prompt = SummaryPrompt.combine(Array(rendered[start...next]), language: language)
            if await model.tokenCount(prompt) > budget {
                groups.append(start..<next)
                start = next
            }
        }
        groups.append(start..<rendered.count)

        var combined: [SessionSummary] = []
        for group in groups {
            try Task.checkCancellation()
            if group.count == 1 {
                combined.append(parts[group.lowerBound])
            } else {
                combined += try await generate(Array(rendered[group])) { SummaryPrompt.combine($0, language: language) }
            }
        }
        // Only a budget too small for two partial summaries fails to shrink the list.
        guard combined.count < parts.count else { throw SummaryError.contextTooSmall }
        return try await reduce(combined, budget: budget, language: language)
    }
}

import Foundation

/// The one thing `MapReduceSummarizer` needs from a language model.
///
/// It exists so the chunking and map-reduce logic can be tested without
/// Apple Intelligence, and so another on-device engine can plug in later
/// behind the same `Summarizer` protocol.
public protocol SummaryLanguageModel: Sendable {
    /// Total tokens one request may use: instructions, schema, prompt and answer.
    func contextSize() async -> Int
    /// Tokens every request spends before the prompt (instructions and output schema).
    func fixedOverheadTokens() async -> Int
    /// Tokens `prompt` takes. Exact where the model can count, estimated otherwise.
    func tokenCount(_ prompt: String) async -> Int
    /// Whether the model can write in `language`; if not, the summary is asked for in English.
    func supports(_ language: Locale.Language) async -> Bool
    /// One guided-generation request.
    /// Throws `SummaryModelError.contextSizeExceeded` when the prompt does not fit,
    /// which makes the caller split the input and retry.
    func generate(prompt: String) async throws -> SessionSummary
}

/// Errors a `SummaryLanguageModel` reports that the map-reduce loop acts on.
public enum SummaryModelError: Error, Sendable, Equatable {
    /// The request was larger than the context window.
    case contextSizeExceeded
}

/// Why a summary could not be produced, in words the Library can show.
public enum SummaryError: LocalizedError, Sendable, Equatable {
    /// The model cannot run on this Mac right now (see `Summarizer.availability()`).
    case unavailable(reason: String)
    /// The transcript has no speech to summarize.
    case emptyTranscript
    /// The context window is too small to hold even a single short piece of the transcript.
    case contextTooSmall
    /// The model declined (safety guardrail or refusal).
    case refused(String)
    /// The model does not handle the transcript's language.
    case unsupportedLanguage(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason):
            reason
        case .emptyTranscript:
            String(localized: "The transcript is empty, so there is nothing to summarize.", bundle: .module)
        case .contextTooSmall:
            String(localized: "The on-device model's context is too small to summarize this transcript.", bundle: .module)
        case .refused(let detail):
            String(localized: "The on-device model declined to summarize this call (\(detail)).", bundle: .module)
        case .unsupportedLanguage(let detail):
            String(localized: "The on-device model does not support this transcript's language (\(detail)).", bundle: .module)
        }
    }
}

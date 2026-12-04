#if canImport(FoundationModels)
import CallTapCore
import Foundation
import FoundationModels

/// The schema guided generation fills. Mapped to `SessionSummary` afterwards so
/// the public type stays free of FoundationModels and builds on macOS 14.
@available(macOS 26.0, *)
@Generable
struct GeneratedSummary {
    @Guide(description: "A short title naming what the call was about, at most 8 words, no final punctuation")
    var title: String

    @Guide(description: "The key points of the call, one short sentence each", .count(3...7))
    var keyPoints: [String]

    @Guide(description: "Every task someone said they will do or was asked to do; empty if there are none", .maximumCount(10))
    var actionItems: [GeneratedActionItem]
}

@available(macOS 26.0, *)
@Generable
struct GeneratedActionItem {
    @Guide(description: "What will be done, as a short imperative phrase")
    var task: String

    @Guide(description: "Who will do it: \"Me\", \"Them\" or a name said in the call; empty if not stated")
    var owner: String
}

@available(macOS 26.0, *)
extension GeneratedSummary {
    var sessionSummary: SessionSummary {
        SessionSummary(title: title, bullets: keyPoints, actionItems: actionItems.map { item in
            let owner = item.owner.trimmingCharacters(in: .whitespacesAndNewlines)
            return owner.isEmpty ? item.task : "\(owner): \(item.task)"
        })
    }
}

/// `SystemLanguageModel.default`, the on-device model. Private Cloud Compute is
/// never used: everything in calltap stays on the Mac.
@available(macOS 26.0, *)
struct FoundationModelsLanguageModel: SummaryLanguageModel {
    /// Schema cost assumed where it cannot be measured (before macOS 26.4).
    static let estimatedSchemaTokens = 400

    let model = SystemLanguageModel.default

    static func availability() -> Availability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .ready
        case .unavailable(.deviceNotEligible):
            return .unsupported(reason: String(localized: "This Mac does not support Apple Intelligence, so calls are not summarized.", bundle: .module))
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unsupported(reason: SummaryReasons.appleIntelligenceOff)
        case .unavailable(.modelNotReady):
            return .unsupported(reason: String(localized: "The Apple Intelligence model is still downloading. Summaries start once it is ready.", bundle: .module))
        case .unavailable:
            return .unsupported(reason: String(localized: "Apple Intelligence is not available right now.", bundle: .module))
        }
    }

    func contextSize() async -> Int { model.contextSize }

    func fixedOverheadTokens() async -> Int {
        if #available(macOS 26.4, *),
           let instructions = try? await model.tokenCount(for: Instructions(SummaryPrompt.instructions)),
           let schema = try? await model.tokenCount(for: GeneratedSummary.generationSchema) {
            return instructions + schema
        }
        return FoundationModelsSummarizer.estimateTokens(SummaryPrompt.instructions) + Self.estimatedSchemaTokens
    }

    func tokenCount(_ prompt: String) async -> Int {
        if #available(macOS 26.4, *), let count = try? await model.tokenCount(for: prompt) {
            return count
        }
        return FoundationModelsSummarizer.estimateTokens(prompt)
    }

    func supports(_ language: Locale.Language) async -> Bool {
        model.supportsLocale(Locale(languageCode: language.languageCode, script: language.script))
    }

    func generate(prompt: String) async throws -> SessionSummary {
        // A fresh session per request: map and reduce steps must not see each other's text.
        let session = LanguageModelSession(model: model, instructions: SummaryPrompt.instructions)
        let options = GenerationOptions(temperature: 0.3,
                                        maximumResponseTokens: FoundationModelsSummarizer.outputReserveTokens)
        do {
            return try await session.respond(to: prompt, generating: GeneratedSummary.self, options: options)
                .content.sessionSummary
        } catch {
            throw Self.translate(error)
        }
    }

    /// Maps the framework's errors onto the ones the map-reduce loop and the UI understand.
    /// macOS 27 reports `LanguageModelError`; macOS 26 the older `GenerationError`.
    static func translate(_ error: any Error) -> any Error {
        // `LanguageModelError` ships in the macOS 27 SDK (Swift 6.4); older Xcodes skip it.
        #if compiler(>=6.4)
        if #available(macOS 27.0, *), let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return SummaryModelError.contextSizeExceeded
            case .guardrailViolation, .refusal: return SummaryError.refused(error.localizedDescription)
            case .unsupportedLanguageOrLocale: return SummaryError.unsupportedLanguage(error.localizedDescription)
            default: return error
            }
        }
        #endif
        return translateLegacy(error)
    }

    private static func translateLegacy(_ error: any Error) -> any Error {
        guard let error = error as? LanguageModelSession.GenerationError else { return error }
        switch error {
        case .exceededContextWindowSize: return SummaryModelError.contextSizeExceeded
        case .guardrailViolation, .refusal: return SummaryError.refused(error.localizedDescription)
        case .unsupportedLanguageOrLocale: return SummaryError.unsupportedLanguage(error.localizedDescription)
        default: return error
        }
    }
}
#endif

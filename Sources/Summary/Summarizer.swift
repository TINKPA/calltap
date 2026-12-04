import CallTapCore
import Foundation

/// A session summary: title, key points, action items (§5.7).
/// Named `SessionSummary` rather than `Summary` so it does not shadow the module name.
public struct SessionSummary: Sendable, Codable, Equatable {
    public var title: String
    public var bullets: [String]
    public var actionItems: [String]

    public init(title: String, bullets: [String], actionItems: [String]) {
        self.title = title
        self.bullets = bullets
        self.actionItems = actionItems
    }
}

public protocol Summarizer: Sendable {
    /// Maps the model's `.deviceNotEligible` / `.appleIntelligenceNotEnabled` / `.modelNotReady`.
    func availability() async -> Availability
    func summarize(_ transcript: Transcript, locale: Locale) async throws -> SessionSummary
}

/// On-device `SystemLanguageModel.default` only (never Private Cloud Compute),
/// guided generation, map-reduce over chunks sized from `contextSize` (§5.7).
public struct FoundationModelsSummarizer: Summarizer {
    /// Tokens kept free for the model's answer in each call.
    public static let outputReserveTokens = 1500

    public init() {}
    public func availability() async -> Availability { .unsupported(reason: "not implemented yet") }
    public func summarize(_ transcript: Transcript, locale: Locale) async throws -> SessionSummary {
        throw NotImplemented("FoundationModelsSummarizer.summarize")
    }

    /// Token estimate where `tokenCount(for:)` is unavailable (before macOS 26.4).
    public static func estimateTokens(_ text: String) -> Int {
        var cjk = 0
        for scalar in text.unicodeScalars where (0x3400...0x9FFF).contains(scalar.value) || (0xF900...0xFAFF).contains(scalar.value) {
            cjk += 1
        }
        let words = text.split { $0.isWhitespace || $0.isPunctuation }.filter { $0.unicodeScalars.allSatisfy { $0.isASCII } }.count
        return Int((Double(cjk) * 0.6 + Double(words) * 1.4).rounded(.up))
    }
}

import CallTapCore
import Foundation

/// A session summary: title, key points, action items (§5.7).
/// Named `SessionSummary` rather than `Summary` so it does not shadow the module name.
///
/// An action item whose owner was stated in the call reads "Owner: task",
/// so the owner survives in `summary.md` without a second field.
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
///
/// Below macOS 26, or where Apple Intelligence is off or unsupported,
/// `availability()` says why and `summarize` throws `SummaryError.unavailable`.
public struct FoundationModelsSummarizer: Summarizer {
    /// Tokens kept free for the model's answer in each call.
    public static let outputReserveTokens = 1500

    /// The engine name recorded in the manifest's `ArtifactStatus.done`.
    public static let engineID = "apple.foundationmodels"

    public init() {}

    public func availability() async -> Availability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return FoundationModelsLanguageModel.availability()
        }
        #endif
        return .unsupported(reason: String(localized: "Summaries need macOS 26 or later with Apple Intelligence.", bundle: .module))
    }

    public func summarize(_ transcript: Transcript, locale: Locale) async throws -> SessionSummary {
        if case .unsupported(let reason) = await availability() {
            throw SummaryError.unavailable(reason: reason)
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let engine = MapReduceSummarizer(model: FoundationModelsLanguageModel(),
                                             outputReserveTokens: Self.outputReserveTokens)
            return try await engine.summarize(transcript, locale: locale)
        }
        #endif
        throw SummaryError.unavailable(reason: String(localized: "Summaries need macOS 26 or later with Apple Intelligence.", bundle: .module))
    }

    /// Token estimate where `tokenCount(for:)` is unavailable (before macOS 26.4):
    /// 0.6 per CJK character (Han, kana, Hangul) and 1.4 per word of any other
    /// script. Words with accents or in Cyrillic count too; leaving them out made
    /// a Japanese, Korean or Vietnamese transcript look nearly free, so whole
    /// transcripts went to the model in one request and failed first.
    public static func estimateTokens(_ text: String) -> Int {
        var cjk = 0
        for scalar in text.unicodeScalars where isCJK(scalar) { cjk += 1 }
        let words = text.split { $0.isWhitespace || $0.isPunctuation }
            .filter { word in word.unicodeScalars.contains { !isCJK($0) && !$0.properties.isWhitespace } }
            .count
        return Int((Double(cjk) * 0.6 + Double(words) * 1.4).rounded(.up))
    }

    /// Scripts written without spaces between words (Hangul too, which tokenizes like them).
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF,   // Hangul jamo
             0x3040...0x30FF,   // Hiragana, Katakana
             0x3100...0x312F,   // Bopomofo
             0x3130...0x318F,   // Hangul compatibility jamo
             0x31F0...0x31FF,   // Katakana phonetic extensions
             0x3400...0x4DBF,   // CJK extension A
             0x4E00...0x9FFF,   // CJK unified ideographs
             0xAC00...0xD7AF,   // Hangul syllables
             0xF900...0xFAFF,   // CJK compatibility ideographs
             0xFF66...0xFF9F,   // Half-width katakana
             0x20000...0x323AF: // CJK extensions B–H
            true
        default:
            false
        }
    }
}

/// User-facing reasons the summarizer reports, localized in this module.
public enum SummaryReasons {
    public static var appleIntelligenceOff: String {
        String(localized: "Turn on Apple Intelligence in System Settings to get call summaries.", bundle: .module)
    }
}

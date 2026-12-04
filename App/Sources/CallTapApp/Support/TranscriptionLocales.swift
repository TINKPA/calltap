import Foundation
import Speech

/// Languages offered in the transcription picker.
///
/// On macOS 26+ this is what Apple's on-device engines support; before
/// that, a short list of common languages (the legacy engine only works for
/// languages whose Dictation asset is installed, and says so in its status).
enum TranscriptionLocales {
    static let fallback = [
        "en-US", "en-GB", "en-AU", "en-CA", "en-IN", "zh-CN", "zh-TW", "zh-HK", "yue-CN", "ja-JP", "ko-KR",
        "fr-FR", "de-DE", "es-ES", "es-MX", "it-IT", "pt-BR", "ru-RU", "nl-NL",
    ]

    static func available() async -> [String] {
        if #available(macOS 26.0, *) {
            let speech = await SpeechTranscriber.supportedLocales
            let dictation = await DictationTranscriber.supportedLocales
            let ids = Set((speech + dictation).map { $0.identifier(.bcp47) })
            if !ids.isEmpty { return Array(ids) }
        }
        return fallback
    }
}

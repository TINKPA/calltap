import CallTapCore
import CoreMedia
import Foundation
@preconcurrency import AVFAudio
import Speech

/// One `SpeechAnalyzer` pass over a whole file, shared by the macOS 26 engines.
@available(macOS 26, *)
enum AnalyzerRun {
    /// Feeds `audio` to `module` and hands each final result to `handle`.
    /// Only `AVAudioFile` input is used: the other input providers are
    /// macOS 27-only (§2). CAF and AAC `.m4a` at any rate read directly.
    static func run<Results: AsyncSequence & Sendable>(
        _ audio: URL, module: any SpeechModule, results: Results,
        handle: (Results.Element) -> Void
    ) async throws where Results.Element: SpeechModuleResult {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: audio)
        } catch {
            throw TranscriptionError.unreadableAudio(error.localizedDescription)
        }
        guard file.length > 0 else { return }
        let options = SpeechAnalyzer.Options(priority: Task.currentPriority, modelRetention: .lingering)
        let analyzer = try await SpeechAnalyzer(inputAudioFile: file, modules: [module],
                                                options: options, finishAfterFile: true)
        try await withTaskCancellationHandler {
            for try await result in results where result.isFinal {
                handle(result)
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}

@available(macOS 26, *)
extension TimedRun {
    /// The runs of a recogniser result, carrying the `.audioTimeRange` and
    /// `.transcriptionConfidence` attributes the engines ask for.
    static func runs(in text: AttributedString) -> [TimedRun] {
        text.runs.map { run in
            let range = run.audioTimeRange.map(\.seconds)
            return TimedRun(text: String(text[run.range].characters),
                            start: range?.lowerBound, end: range?.upperBound,
                            confidence: run.transcriptionConfidence)
        }
    }
}

extension CMTimeRange {
    /// Start…end in seconds; an invalid range collapses to 0…0.
    var seconds: ClosedRange<Double> {
        let start = self.start.seconds.isFinite ? self.start.seconds : 0
        let end = self.end.seconds.isFinite ? self.end.seconds : start
        return start...max(start, end)
    }
}

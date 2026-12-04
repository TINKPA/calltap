@preconcurrency import AVFAudio
import CallTapCore
import Foundation
import os
import Speech

/// On-device `SFSpeechRecognizer`, chunked into ≤ 55 s pieces (macOS 14.4–15).
///
/// Only languages whose Dictation asset the user installed in System
/// Settings › Keyboard › Dictation work offline (usually English); apps
/// cannot trigger that download, so `prepare()` has nothing to do. Every
/// file is cut at silences into pieces of at most `maxChunkSeconds`, one
/// request each, with timestamps offset by the piece's start.
public struct LegacySpeechEngine: Transcriber {
    public static let id = "apple.sfspeechrecognizer"
    public static let maxChunkSeconds: Double = 55
    public init() {}

    /// The recogniser locale for `locale`, with a full region, or nil.
    public static func resolvedLocale(for locale: Locale) -> Locale? {
        let wanted = LocaleCatalog.withRegion(locale)
        let supported = SFSpeechRecognizer.supportedLocales()
        if let exact = supported.first(where: { LocaleCatalog.same($0, wanted) }) { return exact }
        // zh-Hans-CN and zh-CN name the same recogniser: compare language and region.
        return supported.first {
            $0.language.languageCode == wanted.language.languageCode && $0.region == wanted.region
        }
    }

    public func availability(locale: Locale) async -> Availability {
        guard let resolved = Self.resolvedLocale(for: locale),
              let recognizer = SFSpeechRecognizer(locale: resolved) else {
            return .unsupported(reason: TranscriptionError.unsupportedLocale(locale.identifier(.bcp47)).localizedDescription)
        }
        guard recognizer.supportsOnDeviceRecognition else {
            let language = LocaleCatalog.displayName(for: resolved.identifier(.bcp47))
            return .unsupported(reason: String(localized: "Install \(language) in System Settings › Keyboard › Dictation to transcribe it on this Mac.", bundle: .module))
        }
        return .ready
    }

    public func prepare(locale: Locale) async throws {
        if case .unsupported = await availability(locale: locale) {
            throw TranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
        }
    }

    public func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error> {
        SegmentStream.make { yield in
            guard let resolved = Self.resolvedLocale(for: locale) else {
                throw TranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
            }
            guard await availability(locale: resolved) == .ready else {
                throw TranscriptionError.modelNotInstalled(resolved.identifier(.bcp47))
            }
            let file: AVAudioFile
            let levels: [Float]
            do {
                file = try AVAudioFile(forReading: audio)
                levels = try SilenceChunker.levels(of: file)
            } catch let error as TranscriptionError {
                throw error
            } catch {
                throw TranscriptionError.unreadableAudio(error.localizedDescription)
            }
            let duration = Double(file.length) / file.processingFormat.sampleRate
            for piece in SilenceChunker.plan(levels: levels, duration: duration, maxChunk: Self.maxChunkSeconds) {
                try Task.checkCancellation()
                guard let buffer = try SilenceChunker.monoBuffer(of: file, range: piece) else { continue }
                let runs = try await Recognition.runs(in: buffer, locale: resolved, offset: piece.lowerBound)
                for segment in SegmentBuilder.sentences(from: runs, fallback: piece) {
                    yield(segment)
                }
            }
        }
    }
}

/// One `SFSpeechAudioBufferRecognitionRequest`, bridged to async.
private enum Recognition {
    /// "No speech detected": a silent piece, not a failure.
    static let noSpeechCode = 1110

    static func runs(in buffer: AVAudioPCMBuffer, locale: Locale, offset: Double) async throws -> [TimedRun] {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw TranscriptionError.unsupportedLocale(locale.identifier(.bcp47))
        }
        // The default queue is main; a private one works in the CLI and tests too.
        recognizer.queue = OperationQueue()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.append(buffer)
        request.endAudio()

        let handle = TaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let once = ResumeOnce(continuation)
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        once.resume(.success(runs(of: result.bestTranscription, offset: offset)))
                    } else if let error {
                        let ns = error as NSError
                        if ns.domain == "kAFAssistantErrorDomain" && ns.code == noSpeechCode {
                            once.resume(.success([]))
                        } else {
                            once.resume(.failure(error))
                        }
                    }
                }
                handle.set(task)
            }
        } onCancel: {
            handle.cancel()
        }
    }

    static func runs(of transcription: SFTranscription, offset: Double) -> [TimedRun] {
        var previous: String?
        return transcription.segments.map { word in
            let text = SegmentBuilder.separator(between: previous, and: word.substring) + word.substring
            previous = word.substring
            let start = offset + word.timestamp
            return TimedRun(text: text, start: start, end: start + word.duration,
                            confidence: Double(word.confidence))
        }
    }
}

/// Lets cancellation reach the recogniser task from another thread, even
/// when it arrives before the task exists. `SFSpeechRecognitionTask` is not
/// `Sendable`, but `cancel()` is safe from any thread; the lock guards the rest.
private final class TaskHandle: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var task: SFSpeechRecognitionTask?
    private var cancelled = false

    func set(_ task: SFSpeechRecognitionTask) {
        lock.withLockUnchecked {
            self.task = task
            if cancelled { task.cancel() }
        }
    }

    func cancel() {
        lock.withLockUnchecked {
            cancelled = true
            task?.cancel()
        }
    }
}

/// Resumes a continuation at most once; the recogniser may call back again
/// after the final result (with a cancellation error, for instance).
private final class ResumeOnce<Value: Sendable>: Sendable {
    private let continuation: OSAllocatedUnfairLock<CheckedContinuation<Value, Error>?>
    init(_ continuation: CheckedContinuation<Value, Error>) {
        self.continuation = OSAllocatedUnfairLock(initialState: continuation)
    }
    func resume(_ result: Result<Value, Error>) {
        continuation.withLock { pending in
            pending?.resume(with: result)
            pending = nil
        }
    }
}

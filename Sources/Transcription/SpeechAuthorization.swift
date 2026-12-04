import CallTapCore
import Foundation
import os
import Speech

/// Speech-recognition permission, asked for lazily (§5.6): on-device
/// recognition ran without it in Phase 1, so the app only prompts after a
/// transcription actually fails as not authorized.
enum SpeechAuthorization {
    static let usageDescriptionKey = "NSSpeechRecognitionUsageDescription"

    /// kAFAssistantErrorDomain 1700 is the recogniser's "not authorized";
    /// a denied or restricted status explains any failure as well.
    static func isNotAuthorized(_ error: Error) -> Bool {
        if let error = error as? TranscriptionError { return error == .notAuthorized }
        let ns = error as NSError
        if ns.domain == "kAFAssistantErrorDomain" && ns.code == 1700 { return true }
        let status = SFSpeechRecognizer.authorizationStatus()
        return status == .denied || status == .restricted
    }

    /// Asks once when undetermined. Returns whether a retry can succeed.
    /// Without the Info.plist key (CLI, tests) `requestAuthorization` would
    /// crash the process, so it is not called there.
    static func request() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            guard Bundle.main.object(forInfoDictionaryKey: usageDescriptionKey) != nil else {
                Log.transcription.error("speech recognition not authorized and no usage description to ask with")
                return false
            }
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            Log.transcription.info("speech authorization answered: \(status.rawValue)")
            return status == .authorized
        default:
            return false
        }
    }
}

/// The stream every engine returns: runs `body` in a task that stops when
/// the consumer stops listening, and retries once after asking for speech
/// permission if the first attempt failed as not authorized before
/// producing anything.
enum SegmentStream {
    static func make(
        _ body: @escaping @Sendable (_ yield: @escaping @Sendable (Segment) -> Void) async throws -> Void
    ) -> AsyncThrowingStream<Segment, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let produced = Counter()
                let yield: @Sendable (Segment) -> Void = { segment in
                    produced.increment()
                    continuation.yield(segment)
                }
                do {
                    do {
                        try await body(yield)
                    } catch where produced.value == 0 && !Task.isCancelled && SpeechAuthorization.isNotAuthorized(error) {
                        guard await SpeechAuthorization.request() else { throw TranscriptionError.notAuthorized }
                        try await body(yield)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Counts yielded segments across the stream's task and the engine's callbacks.
final class Counter: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}

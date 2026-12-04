import CallTapCore
import Foundation
import Hooks
import Library
import Summary
import Transcription

/// `finished → compress → transcribe (two tracks in parallel) → merge → summarize → hook` (§7).
/// Persistent (`queue.json` in Application Support) so a quit or crash resumes;
/// one session at a time; pauses while a call is being recorded.
public actor PostProcessingQueue {
    public enum Step: String, Codable, Sendable, CaseIterable {
        case compress, transcribe, merge, summarize, hook
    }

    /// Progress for the UI: which session is at which step.
    public struct Update: Sendable, Equatable {
        public let sessionID: UUID
        public let step: Step?
        /// 0…1 within the step when known.
        public let fraction: Double?
        public let finished: Bool
        public let error: String?
        public init(sessionID: UUID, step: Step?, fraction: Double?, finished: Bool, error: String?) {
            self.sessionID = sessionID
            self.step = step
            self.fraction = fraction
            self.finished = finished
            self.error = error
        }
    }

    public nonisolated let updates: AsyncStream<Update>
    private let continuation: AsyncStream<Update>.Continuation
    private let store: SessionStore
    private let stateFile: URL

    public init(store: SessionStore, stateFile: URL) {
        self.store = store
        self.stateFile = stateFile
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
    }

    public func enqueue(_ id: UUID) {}
    /// Re-runs `step` and every step after it.
    public func retry(_ id: UUID, from step: Step) {}
    public func setPaused(_ paused: Bool) {}
    /// Sessions waiting or in progress, in order.
    public func pending() -> [UUID] { [] }
}

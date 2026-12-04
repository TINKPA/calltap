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

    private let store: SessionStore
    private let stateFile: URL

    public init(store: SessionStore, stateFile: URL) {
        self.store = store
        self.stateFile = stateFile
    }

    public func enqueue(_ id: UUID) {}
    /// Re-runs `step` and every step after it.
    public func retry(_ id: UUID, from step: Step) {}
    public func setPaused(_ paused: Bool) {}
}

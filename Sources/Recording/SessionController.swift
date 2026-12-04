import AudioCapture
import CallTapCore
import Combine
import Detection
import Foundation
import Library

/// Owns the one live session: feeds `CallDetector`, drives the two
/// `TrackRecorder`s, writes the manifest, then hands the finished session to
/// the post-processing queue (§5.4, §6.3, §7).
@MainActor
public final class SessionController: ObservableObject {
    public enum Mode: String, Codable, Sendable { case ask, auto, manual }

    public struct Session: Sendable, Equatable {
        public let id: UUID
        public let target: CallTarget
        public let startedAt: Date
    }

    public enum State: Sendable, Equatable {
        case idle
        /// Ask mode: recording, waiting up to `askTimeout` for Keep / Don't record.
        case pending(Session)
        case recording(Session)
        case finishing
    }

    /// Ask mode keeps the recording when nobody answers within this time.
    public static let askTimeout: TimeInterval = 5

    @Published public private(set) var state: State = .idle
    public var mode: Mode

    private let store: SessionStore
    private var detector: CallDetector

    public init(store: SessionStore, catalog: AppCatalog, mode: Mode = .ask,
                tuning: DetectorTuning = .default) {
        self.store = store
        self.mode = mode
        self.detector = CallDetector(catalog: catalog, tuning: tuning)
    }

    public func startManually(target: CallTarget) {}
    public func stop() {}
    /// The user confirmed in Ask mode.
    public func keep() {}
    /// The user skipped: stop and move the folder to the Trash.
    public func discard() {}
    /// Discard and add a per-app deny entry.
    public func neverForApp() {}
}

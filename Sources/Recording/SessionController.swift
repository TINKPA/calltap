import AudioCapture
import CallTapCore
import Combine
import Detection
import Foundation
import Library

/// Owns the one live session: feeds `CallDetector`, drives the two
/// `TrackRecorder`s, writes the manifest, then hands the finished session to
/// the post-processing queue (§5.4, §6.3, §7). Everything the UI shows about
/// the live state is a `@Published` property here.
@MainActor
public final class SessionController: ObservableObject {
    public enum Mode: String, Codable, Sendable, CaseIterable { case ask, auto, manual }

    public struct Session: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let target: CallTarget
        public let startedAt: Date
        public let folder: URL
        public init(id: UUID, target: CallTarget, startedAt: Date, folder: URL) {
            self.id = id
            self.target = target
            self.startedAt = startedAt
            self.folder = folder
        }
    }

    public enum State: Sendable, Equatable {
        /// Detection off (paused by the user, or not started).
        case idle
        /// Watching for calls.
        case listening
        /// Manual mode: a call was detected; waiting for the user to press Record.
        case detected(CallTarget)
        /// Ask mode: already recording, waiting up to `askTimeout` for Keep / Don't record.
        case pending(Session)
        case recording(Session)
        /// Closing files after a stop.
        case finishing
    }

    /// Ask mode keeps the recording when nobody answers within this time.
    public static let askTimeout: TimeInterval = 5

    @Published public private(set) var state: State = .idle
    /// Peak dBFS, refreshed once a second while recording; -120 = silence.
    @Published public private(set) var remoteLevel: Double = -120
    @Published public private(set) var micLevel: Double = -120
    /// Set while a track reports a problem; the UI shows it on the session and in the menu.
    @Published public private(set) var healthWarning: TrackHealth? = nil
    /// True once per launch when the remote track looks like a denied System Audio permission (§6.1 rule 7).
    @Published public var showSystemAudioAlert: Bool = false
    /// Last error the user should see (could not start a recording, etc.).
    @Published public var lastError: String? = nil

    public let settings: SettingsStore
    public let store: SessionStore
    public let queue: PostProcessingQueue

    public init(settings: SettingsStore, store: SessionStore, catalog: AppCatalog,
                monitor: AudioProcessMonitor, queue: PostProcessingQueue) {
        self.settings = settings
        self.store = store
        self.queue = queue
    }

    /// Start or stop watching for calls (menu "Pause detection").
    public func startListening() {}
    public func stopListening() {}

    public func startManually(target: CallTarget) {}
    public func stop() {}
    /// The user confirmed in Ask mode.
    public func keep() {}
    /// The user skipped: stop and move the folder to the Trash.
    public func discard() {}
    /// Discard and add a per-app deny entry.
    public func neverForApp() {}

    /// Apps that could be recorded right now (menu "Record…" submenu).
    public func recordableApps() -> [CallTarget] { [] }
}

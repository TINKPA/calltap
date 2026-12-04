import CallTapCore
import Foundation
import Recording

/// What the call is called in prompts: "Recording Zoom meeting", "Recording
/// Slack huddle" (§6.3: the title adapts).
enum CallNoun: Hashable, Sendable {
    case call, meeting, huddle

    static func of(_ target: CallTarget) -> CallNoun {
        let ids = (target.catalogID + " " + target.bundleID).lowercased()
        if ids.contains("slack") { return .huddle }
        switch target.kind {
        case .meeting, .browser: return .meeting
        case .app, .chat: return .call
        }
    }

    func recordingTitle(_ app: String) -> String {
        switch self {
        case .call: L("Recording \(app) call")
        case .meeting: L("Recording \(app) meeting")
        case .huddle: L("Recording \(app) huddle")
        }
    }

    func detectedTitle(_ app: String) -> String {
        switch self {
        case .call: L("\(app) call detected")
        case .meeting: L("\(app) meeting detected")
        case .huddle: L("\(app) huddle detected")
        }
    }
}

/// The menu header's state, reduced from `SessionController.State`.
enum LiveStatus: Equatable, Sendable {
    case paused
    case listening
    /// Manual mode: a call is going on and waits for Record.
    case detected(CallTarget)
    /// Ask mode: recording, waiting for Keep / Don't record.
    case pending(CallTarget, startedAt: Date)
    case recording(CallTarget, startedAt: Date)
    case finishing

    init(_ state: SessionController.State) {
        switch state {
        case .idle: self = .paused
        case .listening: self = .listening
        case .detected(let target): self = .detected(target)
        case .pending(let s): self = .pending(s.target, startedAt: s.startedAt)
        case .recording(let s): self = .recording(s.target, startedAt: s.startedAt)
        case .finishing: self = .finishing
        }
    }

    var isRecording: Bool {
        switch self {
        case .pending, .recording: true
        default: false
        }
    }

    /// No recording is open, so the app can quit or switch libraries without losing audio.
    var isQuiet: Bool {
        switch self {
        case .paused, .listening, .detected: true
        case .pending, .recording, .finishing: false
        }
    }

    /// Unlocalized name for the log.
    var logName: String {
        switch self {
        case .paused: "paused"
        case .listening: "listening"
        case .detected(let t): "detected \(t.appName)"
        case .pending(let t, _): "pending \(t.appName)"
        case .recording(let t, _): "recording \(t.appName)"
        case .finishing: "finishing"
        }
    }

    var target: CallTarget? {
        switch self {
        case .detected(let t), .pending(let t, _), .recording(let t, _): t
        default: nil
        }
    }

    var startedAt: Date? {
        switch self {
        case .pending(_, let d), .recording(_, let d): d
        default: nil
        }
    }

    /// Header text without the timer.
    var title: String {
        switch self {
        case .paused: L("Detection paused")
        case .listening: L("Listening for calls")
        case .detected(let t): CallNoun.of(t).detectedTitle(t.appName)
        case .pending(let t, _), .recording(let t, _): L("Recording \(t.appName)")
        case .finishing: L("Saving recording…")
        }
    }

    /// Menu bar icon.
    var symbol: String {
        switch self {
        case .paused: "pause.circle"
        case .listening, .finishing: "waveform.circle"
        case .detected: "phone.circle.fill"
        case .pending, .recording: "record.circle.fill"
        }
    }
}

/// Level meter fill: maps dBFS to 0…1 on a -60…0 dB scale, the range where
/// speech lives; anything at or below -60 (incl. digital silence) is empty.
enum LevelScale {
    static let floorDB = -60.0

    static func fraction(_ db: Double) -> Double {
        guard db.isFinite else { return 0 }
        return min(1, max(0, (db - floorDB) / -floorDB))
    }
}

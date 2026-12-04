import CallTapCore
import Foundation
import Recording

/// Where a session is in the post-processing pipeline, as one value the
/// menu and the Library both show.
enum ProcessingState: Hashable, Sendable {
    case recording
    case queued
    case working(PostProcessingQueue.Step, fraction: Double?)
    case summarized
    case transcribed
    case notTranscribed
    case failed(String)
    case unavailable(String)

    var label: String {
        switch self {
        case .recording: L("Recording")
        case .queued: L("Waiting to process")
        case .working(let step, let fraction):
            if let fraction { L("\(step.progressLabel) \(fraction.formatted(.percent.precision(.fractionLength(0))))") }
            else { step.progressLabel }
        case .summarized: L("Summarized")
        case .transcribed: L("Transcribed")
        case .notTranscribed: L("Not transcribed")
        case .failed: L("Processing failed")
        case .unavailable: L("No transcript")
        }
    }

    var symbol: String {
        switch self {
        case .recording: "record.circle.fill"
        case .queued: "clock"
        case .working: "gearshape.2"
        case .summarized: "text.badge.checkmark"
        case .transcribed: "text.quote"
        case .notTranscribed: "minus.circle"
        case .failed: "exclamationmark.circle.fill"
        case .unavailable: "text.badge.xmark"
        }
    }

    var isBusy: Bool {
        switch self {
        case .queued, .working, .recording: true
        default: false
        }
    }
}

extension PostProcessingQueue.Step {
    var progressLabel: String {
        switch self {
        case .compress: L("Compressing…")
        case .transcribe: L("Transcribing…")
        case .merge: L("Merging…")
        case .summarize: L("Summarizing…")
        case .hook: L("Running hook…")
        }
    }
}

/// Something about a recording the user should know (silent remote side, failed hook).
struct HealthWarning: Hashable, Sendable {
    var message: String
}

/// A session reduced to what lists show. Built from the manifest plus live
/// queue progress, never from audio files.
struct SessionListItem: Identifiable, Hashable, Sendable {
    var id: UUID
    var title: String
    var app: String
    var bundleID: String
    var startedAt: Date
    var duration: TimeInterval?
    var processing: ProcessingState
    var warnings: [HealthWarning]
}

enum SessionPresentation {
    static let suspectNoPermissionFlag = "suspectNoPermission"

    static func item(_ m: SessionManifest, summaryTitle: String?, update: PostProcessingQueue.Update?,
                     queued: Bool, live: Bool) -> SessionListItem {
        SessionListItem(id: m.id, title: title(m, summaryTitle: summaryTitle), app: m.app, bundleID: m.bundleID,
                        startedAt: m.startedAt, duration: duration(m),
                        processing: processing(m, update: update, queued: queued, live: live),
                        warnings: warnings(m))
    }

    /// The user's name wins, then the summary's title, then "<App> call" (§5.7).
    static func title(_ m: SessionManifest, summaryTitle: String?) -> String {
        if let t = m.userTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        if let t = summaryTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        return L("\(m.app) call")
    }

    /// Whether Rename should write: the field was prefilled with the title
    /// shown, so saving it unchanged on a session without a name of its own
    /// is no rename at all.
    static func renameChangesTitle(_ m: SessionManifest, to text: String, current: String?) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if m.userTitle == nil { return !trimmed.isEmpty && trimmed != current }
        return true
    }

    static func duration(_ m: SessionManifest) -> TimeInterval? {
        if let end = m.endedAt { return max(0, end.timeIntervalSince(m.startedAt)) }
        let longest = m.tracks.map(\.duration).max() ?? 0
        return longest > 0 ? longest : nil
    }

    static func processing(_ m: SessionManifest, update: PostProcessingQueue.Update?, queued: Bool,
                           live: Bool) -> ProcessingState {
        if live { return .recording }
        if let update {
            if let error = update.error { return .failed(error) }
            if !update.finished {
                if let step = update.step { return .working(step, fraction: update.fraction) }
                return .queued
            }
        }
        switch m.transcript {
        case .failed(let message): return .failed(message)
        case .unavailable(let reason): return .unavailable(reason)
        case .pending: return queued ? .queued : .notTranscribed
        case .done:
            if case .done = m.summary { return .summarized }
            return .transcribed
        }
    }

    /// A health flag (`DetectionInfo.healthFlags`) in words. Unknown flags
    /// keep their raw name so nothing is hidden.
    static func flagMessage(_ flag: String) -> String {
        switch flag {
        case suspectNoPermissionFlag:
            return L("The other side recorded as silence. System Audio Recording may be off.")
        case "micUnavailable":
            return L("The microphone could not be recorded; only the other side was.")
        case "interrupted":
            return L("CallTap quit while recording; the recording ends there.")
        case "emptyTrack.remote":
            return L("The other side's track is empty.")
        case "emptyTrack.mic":
            return L("Your track is empty.")
        default:
            if flag.hasPrefix("compressionFailed.") { return L("A track could not be compressed.") }
            return L("Recording problem: \(flag)")
        }
    }

    /// The microphone the "Me" track was recorded from, if the manifest names it.
    static func inputDevice(_ m: SessionManifest) -> String? {
        guard let name = m.tracks.first(where: { $0.name == .mic })?.inputDevice?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    static func warnings(_ m: SessionManifest) -> [HealthWarning] {
        var result: [HealthWarning] = []
        for flag in m.detection.healthFlags {
            result.append(HealthWarning(message: flagMessage(flag)))
        }
        if let remote = m.tracks.first(where: { $0.name == .remote }), remote.duration > 0, remote.peakDB <= -120,
           !m.detection.healthFlags.contains(suspectNoPermissionFlag) {
            result.append(HealthWarning(message: L("The other side's track is completely silent.")))
        }
        for track in m.tracks {
            if let error = track.compressionError {
                result.append(HealthWarning(message: track.name == .remote
                    ? L("The other side's track was not compressed: \(error)")
                    : L("Your track was not compressed: \(error)")))
            }
        }
        if case .failed(let message) = m.summary {
            result.append(HealthWarning(message: L("Summary failed: \(message)")))
        }
        if let hook = m.hook, hook.timedOut || (hook.exitCode ?? 0) != 0 {
            result.append(HealthWarning(message: hook.timedOut ? L("The hook timed out.")
                                        : L("The hook exited with code \(String(hook.exitCode ?? 0)).")))
        }
        return result
    }
}

/// Shared formatters, so every screen shows durations the same way.
enum Formatters {
    /// "57 min", "1 hr 3 min", "45 sec" (localized).
    static func duration(_ seconds: TimeInterval) -> String {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.maximumUnitCount = 2
        f.allowedUnits = seconds >= 60 ? [.hour, .minute] : [.second]
        return f.string(from: seconds.rounded()) ?? ""
    }

    /// "Dec 2, 8:16 AM" for list rows; the year only when it is not this year.
    static func listDate(_ date: Date, now: Date = Date()) -> String {
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
        return date.formatted(sameYear ? style : style.year())
    }

    /// "12:04", "1:02:09": a running clock.
    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

import CallTapCore
import Foundation

public enum StopReason: String, Sendable, Codable {
    /// Neither output nor mic for `idleLimit` seconds (§6.1 rule 5).
    case callEnded
    /// Screen Sharing guard: remote had sound, then silent for `remoteGoneSeconds`.
    case remoteSilentLong
    case tooShort
    /// The same app began a new call; this one closes and a new one starts.
    case newCallStarted
    case user
}

public enum DiscardReason: String, Sendable, Codable {
    /// Screen Sharing guard: remote silent for the first `noRemoteSeconds`.
    case falsePositiveScreenSharing
    case userSkipped
    case tooShort
}

public enum DetectorAction: Sendable, Equatable, Codable {
    case startRecording(target: CallTarget, trigger: String)
    case stopRecording(reason: StopReason)
    case discardRecording(reason: DiscardReason)
    case suppress(bundleID: String)
    case unsuppress(bundleID: String)
    /// Rule 7: show the one-time System Audio Recording alert.
    case warnNoPermission
}

extension DetectorAction: CustomStringConvertible {
    /// One line for logs and `calltap detect --replay`.
    public var description: String {
        switch self {
        case let .startRecording(target, trigger):
            "start \(target.appName) (\(target.bundleID), pid \(target.pid), objects \(target.objectIDs)) by \(trigger)"
        case let .stopRecording(reason): "stop: \(reason.rawValue)"
        case let .discardRecording(reason): "discard: \(reason.rawValue)"
        case let .suppress(bundleID): "suppress \(bundleID)"
        case let .unsuppress(bundleID): "unsuppress \(bundleID)"
        case .warnNoPermission: "warn: system audio permission may be off"
        }
    }
}

/// Names of the rules that start a recording, stored in `DetectionInfo.trigger`.
public enum DetectionTrigger {
    /// A catalogued app outputs while some process uses the mic.
    public static let outputAndMic = "output+mic"
    /// A catalogued app with `micAloneStarts` uses the mic.
    public static let micAloneStarts = "micAloneStarts"
    /// §6.2 base rule: the browser's own processes use the mic and output.
    public static let browserMicAndOutput = "browserMicAndOutput"
    /// §6.2 hint 1: Chromium's "WebRTC has active PeerConnections" assertion.
    public static let webRTCAssertion = "webrtcAssertion"
    /// §6.2 hint 2: a meeting tab URL read through Apple Events.
    public static let tabURL = "tabURL"
    /// §6.2 hint 3: a meeting window title read through Accessibility.
    public static let windowTitle = "windowTitle"
    /// §6.1 rule 5 exception: the app's in-call power assertions were replaced.
    public static let newCall = "newCall"

    static func forHint(_ source: MeetingHint.HintSource) -> String {
        switch source {
        case .powerAssertion: webRTCAssertion
        case .appleEvents: tabURL
        case .accessibility: windowTitle
        }
    }
}

/// What detection needs to know about the session in progress, if any.
public struct RecordingState: Sendable, Equatable {
    public var target: CallTarget
    public var startedAt: TimeInterval
    public var remoteEverHadSound: Bool
    public var lastRemoteSoundAt: TimeInterval?
    public var suspectNoPermission: Bool

    public init(target: CallTarget, startedAt: TimeInterval, remoteEverHadSound: Bool = false,
                lastRemoteSoundAt: TimeInterval? = nil, suspectNoPermission: Bool = false) {
        self.target = target
        self.startedAt = startedAt
        self.remoteEverHadSound = remoteEverHadSound
        self.lastRemoteSoundAt = lastRemoteSoundAt
        self.suspectNoPermission = suspectNoPermission
    }
}

/// Pure detection logic: no I/O, no clocks. Fed one `AudioSnapshot` at a time (§5.3).
///
/// Implements §6.1 rules 1–7 and the §6.2 browser rules. The caller owns the
/// recording and reports it back through `step(_:recording:)`; the detector
/// only says what should happen. Every call it announces is remembered until
/// the app has been idle for `idleLimit`, so a call the user stopped or
/// declined is not announced again while it is still going.
public struct CallDetector: Sendable {
    public let catalog: AppCatalog
    public let tuning: DetectorTuning
    /// calltap's own processes, which never pass the mic gate or become a
    /// candidate (rule 1). Processes under calltap's bundle ID prefix are
    /// excluded as well, so replayed traces from another run behave the same.
    public var ownPIDs: Set<pid_t> = [getpid()]

    /// Bundle IDs held back by the Screen Sharing guard until they output or release the mic.
    public private(set) var suppressedBundleIDs: Set<String> = []

    private var pendingSince: [AppFamily.Key: TimeInterval] = [:]
    private var calls: [AppFamily.Key: TrackedCall] = [:]
    private var recordedKey: AppFamily.Key?
    /// `startedAt` of the session the detector already closed; a caller still
    /// reporting it (actions are applied asynchronously) is treated as idle.
    private var closedSessionStart: TimeInterval?
    private var levels = LevelHistory()
    private var warnedNoPermission = false

    public init(catalog: AppCatalog, tuning: DetectorTuning = .default) {
        self.catalog = catalog
        self.tuning = tuning
    }

    public mutating func step(_ snapshot: AudioSnapshot, recording: RecordingState?) -> [DetectorAction] {
        let processes = snapshot.processes.filter { !isOwn($0) }
        var actions = updateSuppression(processes)
        let live = recording.flatMap { $0.startedAt == closedSessionStart ? nil : $0 }
        if let live {
            actions += stepRecording(snapshot, live, processes)
            actions += trackCalls(snapshot, processes, mayAnnounce: false)
        } else {
            recordedKey = nil
            actions += trackCalls(snapshot, processes, mayAnnounce: true)
            if actions.contains(where: \.isStart) { return actions }
            actions += considerStarting(snapshot, processes)
        }
        return actions
    }

    /// Feed the live track levels (once a second while recording) so the
    /// Screen Sharing guard and the permission check can see the remote side.
    public mutating func observeLevels(remoteDB: Double, micDB: Double, health: TrackHealth, at time: TimeInterval) {
        levels.lastLevelAt = time
        if remoteDB > tuning.soundDB { levels.lastSoundAt = time }
        if health == .suspectNoPermission { levels.lastSuspectAt = time }
    }

    // MARK: - Recording

    private mutating func stepRecording(_ s: AudioSnapshot, _ rec: RecordingState,
                                        _ processes: [AudioProcessInfo]) -> [DetectorAction] {
        let key = adopt(rec, processes, s)
        var actions: [DetectorAction] = []
        let session = levels.session(rec)

        if session.suspect && !warnedNoPermission {
            warnedNoPermission = true
            actions.append(.warnNoPermission)
        }
        if let guardAction = screenSharingGuard(s, rec, session) {
            suppressedBundleIDs.insert(rec.target.bundleID)
            close(rec, key)
            return actions + [guardAction, .suppress(bundleID: rec.target.bundleID)]
        }

        let family = calls[key].flatMap { catalog.family(for: $0.target, in: processes) }
        if newCallStarted(key, family, s), let family {
            actions.append(closing(rec, .newCallStarted, end: calls[key]?.idleSince ?? s.time))
            close(rec, key)
            actions.append(announce(family, s, processes, trigger: DetectionTrigger.newCall))
            return actions
        }
        if idleDuration(key, family, s.time) >= tuning.idleLimit {
            actions.append(closing(rec, .callEnded, end: calls[key]?.idleSince ?? s.time))
            close(rec, key)
        }
        return actions
    }

    /// The tracked call behind `rec`, created when the recording was started by hand.
    private mutating func adopt(_ rec: RecordingState, _ processes: [AudioProcessInfo],
                                _ s: AudioSnapshot) -> AppFamily.Key {
        if let key = recordedKey, calls[key]?.target.catalogID == rec.target.catalogID { return key }
        let family = catalog.family(for: rec.target, in: processes)
        let key = family?.key ?? AppFamily.Key(catalogID: rec.target.catalogID, pid: rec.target.pid)
        if calls[key] == nil {
            // A recording started by hand may target an app that is not in a call yet
            // (the "Record…" menu lists idle apps): it is not idle until it was active once.
            calls[key] = TrackedCall(target: rec.target, assertions: family.map { inCallAssertions($0, s) } ?? [:],
                                     everActive: family?.isActive ?? false)
        }
        recordedKey = key
        return key
    }

    /// §6.1 rule 6, only for `avconferenced` while Screen Sharing runs.
    private func screenSharingGuard(_ s: AudioSnapshot, _ rec: RecordingState,
                                    _ session: LevelHistory.Session) -> DetectorAction? {
        guard s.screenSharingActive,
              AppCatalog.matches(rec.target.bundleID, [AppCatalog.conferenceBundleID]) else { return nil }
        if rec.remoteEverHadSound || session.everHadSound {
            let last = [rec.lastRemoteSoundAt, session.lastSoundAt].compactMap { $0 }.max() ?? rec.startedAt
            return s.time - last >= tuning.remoteGoneSeconds ? .stopRecording(reason: .remoteSilentLong) : nil
        }
        // Exact zeros with a permission suspicion may be a denied grant, not a false positive: never discard.
        guard session.levelsKnown, !(rec.suspectNoPermission || session.suspect),
              s.time - rec.startedAt >= tuning.noRemoteSeconds else { return nil }
        return .discardRecording(reason: .falsePositiveScreenSharing)
    }

    /// A stop, or a discard when the call itself (up to `end`) was shorter than `minKeepSeconds`.
    private func closing(_ rec: RecordingState, _ reason: StopReason, end: TimeInterval) -> DetectorAction {
        end - rec.startedAt < tuning.minKeepSeconds ? .discardRecording(reason: .tooShort) : .stopRecording(reason: reason)
    }

    private mutating func close(_ rec: RecordingState, _ key: AppFamily.Key) {
        closedSessionStart = rec.startedAt
        calls[key] = nil
        recordedKey = nil
    }

    // MARK: - Calls that are not being recorded

    /// Ages announced calls that are not recorded (declined, stopped by the
    /// user, or Manual mode) and forgets them once idle; announces again when
    /// the same app clearly began a new call.
    private mutating func trackCalls(_ s: AudioSnapshot, _ processes: [AudioProcessInfo],
                                     mayAnnounce: Bool) -> [DetectorAction] {
        var actions: [DetectorAction] = []
        for key in calls.keys.sorted(by: { $0.catalogID < $1.catalogID }) where key != recordedKey {
            guard let call = calls[key] else { continue }
            guard call.everActive else {
                // A by-hand recording of an idle app that was stopped before its call
                // began: forget it, so the real call is announced when it starts.
                calls[key] = nil
                continue
            }
            let family = catalog.family(for: call.target, in: processes)
            if newCallStarted(key, family, s), let family, mayAnnounce, actions.isEmpty {
                calls[key] = nil
                actions.append(announce(family, s, processes, trigger: DetectionTrigger.newCall))
            } else if idleDuration(key, family, s.time) >= tuning.idleLimit {
                calls[key] = nil
            }
        }
        return actions
    }

    // MARK: - Starting

    /// Rules 1–3 and §6.2: the first catalogued family (in catalog order) whose
    /// start condition held for its confirm time.
    private mutating func considerStarting(_ s: AudioSnapshot, _ processes: [AudioProcessInfo]) -> [DetectorAction] {
        let micGate = processes.contains { $0.isUsingMic }
        var stillPending: [AppFamily.Key: TimeInterval] = [:]
        var ready: (AppFamily, String)?
        for family in catalog.families(in: processes) where calls[family.key] == nil && !isSuppressed(family) {
            guard micGate, let (confirm, trigger) = candidacy(family, s) else { continue }
            let since = pendingSince[family.key] ?? s.time
            stillPending[family.key] = since
            if ready == nil, s.time - since >= confirm - 1e-9 { ready = (family, trigger) }
        }
        pendingSince = stillPending
        guard let (family, trigger) = ready else { return [] }
        pendingSince[family.key] = nil
        return [announce(family, s, processes, trigger: trigger)]
    }

    /// How long `family` must keep its start condition, and the rule's name; nil when it is not a candidate.
    private func candidacy(_ family: AppFamily, _ s: AudioSnapshot) -> (TimeInterval, String)? {
        guard family.entry.kind == .browser else {
            if family.isOutputting { return (tuning.startConfirm, DetectionTrigger.outputAndMic) }
            if family.isUsingMic && family.entry.micAloneStarts { return (tuning.startConfirm, DetectionTrigger.micAloneStarts) }
            return nil
        }
        switch hint(for: family, in: s) {
        case let .meeting(source, _)?:
            // The hint only shortens the wait; the browser itself must still use the mic.
            // Output alone (a video while another app records) is not a call, even with a
            // meeting tab open or a stray PeerConnection. Output is not required, so a
            // meeting where everyone else is muted still starts.
            return family.isUsingMic ? (tuning.startConfirm, DetectionTrigger.forHint(source)) : nil
        case .notAMeeting?:
            // Video playback plus dictation in the same browser is not a call.
            return nil
        case nil:
            return family.isUsingMic && family.isOutputting
                ? (tuning.browserStartConfirm, DetectionTrigger.browserMicAndOutput) : nil
        }
    }

    /// The strongest hint for any of the family's processes: a meeting hint
    /// from any source beats a not-a-meeting hint. Power assertions are read
    /// straight from the snapshot too, so traces without hints still work.
    private func hint(for family: AppFamily, in s: AudioSnapshot) -> MeetingHint? {
        let hints = family.pids.sorted().flatMap { pid in
            [s.meetingHints[pid], MeetingHints.fromPowerAssertions(s.powerAssertions[pid] ?? [])].compactMap { $0 }
        }
        return MeetingHints.strongest(hints)
    }

    private mutating func announce(_ family: AppFamily, _ s: AudioSnapshot, _ processes: [AudioProcessInfo],
                                   trigger: String) -> DetectorAction {
        let target = family.target(appName: catalog.displayName(for: family, in: processes))
        calls[family.key] = TrackedCall(target: target, assertions: inCallAssertions(family, s))
        return .startRecording(target: target, trigger: trigger)
    }

    // MARK: - Shared rules

    /// Seconds the call's app has had neither mic nor output; 0 while active.
    /// A call that was never active (started by hand on an idle app) only
    /// counts as idle once its app is gone.
    private mutating func idleDuration(_ key: AppFamily.Key, _ family: AppFamily?, _ now: TimeInterval) -> TimeInterval {
        if family?.isActive == true {
            calls[key]?.idleSince = nil
            calls[key]?.everActive = true
            return 0
        }
        if family != nil, calls[key]?.everActive == false {
            calls[key]?.idleSince = nil
            return 0
        }
        let since = calls[key]?.idleSince ?? now
        calls[key]?.idleSince = since
        return now - since
    }

    /// Rule 5 exception: a meeting or chat app replaced all of its in-call
    /// power assertions, and went quiet (no mic, no output) after the old
    /// ones were last held. Teams releases and recreates them 3–9 s apart
    /// between back-to-back calls. An assertion swap while audio keeps
    /// flowing (video toggled mid-call) is not a new call, and a new PID is an
    /// app restart, so in both cases the new assertions are simply adopted.
    private mutating func newCallStarted(_ key: AppFamily.Key, _ family: AppFamily?, _ s: AudioSnapshot) -> Bool {
        guard let family, family.entry.kind == .meeting || family.entry.kind == .chat,
              let call = calls[key] else { return false }
        var remembered = call.assertions.filter { family.pids.contains($0.key) }
        let current = inCallAssertions(family, s)
        let quiet = call.quietSinceAssertionsHeld || !family.isActive
        var replaced = false
        for (pid, ids) in current {
            if let old = remembered[pid], old.isDisjoint(with: ids) { replaced = true }
            remembered[pid] = ids
        }
        calls[key]?.assertions = remembered
        calls[key]?.quietSinceAssertionsHeld = current.isEmpty && quiet
        return replaced && quiet
    }

    /// Sleep-preventing assertions of the family, minus playback ones, by PID; empty sets omitted.
    private func inCallAssertions(_ family: AppFamily, _ s: AudioSnapshot) -> [pid_t: Set<UInt32>] {
        var result: [pid_t: Set<UInt32>] = [:]
        for pid in family.pids {
            let ids = (s.powerAssertions[pid] ?? []).filter {
                Self.inCallAssertionTypes.contains($0.type) && !MeetingHints.playbackAssertionNames.contains($0.name)
            }.map(\.id)
            if !ids.isEmpty { result[pid] = Set(ids) }
        }
        return result
    }

    private static let inCallAssertionTypes: Set<String> = [
        "NoIdleSleepAssertion", "PreventUserIdleSystemSleep",
        "NoDisplaySleepAssertion", "PreventUserIdleDisplaySleep",
    ]

    /// Lifts suppression once the app outputs (a real call) or lets go of the mic.
    private mutating func updateSuppression(_ processes: [AudioProcessInfo]) -> [DetectorAction] {
        var actions: [DetectorAction] = []
        for bundleID in suppressedBundleIDs.sorted() {
            let own = processes.filter { AppCatalog.matches($0.bundleID, [bundleID]) }
            if own.contains(where: \.isOutputting) || !own.contains(where: \.isUsingMic) {
                suppressedBundleIDs.remove(bundleID)
                actions.append(.unsuppress(bundleID: bundleID))
            }
        }
        return actions
    }

    private func isSuppressed(_ family: AppFamily) -> Bool {
        suppressedBundleIDs.contains(family.mainBundleID)
            || family.entry.bundleIDs.contains { suppressedBundleIDs.contains($0) }
    }

    private func isOwn(_ process: AudioProcessInfo) -> Bool {
        ownPIDs.contains(process.pid) || process.bundleID.hasPrefix(CallTapIdentity.bundleIDPrefix)
    }
}

/// A call the detector announced, recorded or not.
private struct TrackedCall: Sendable {
    var target: CallTarget
    var idleSince: TimeInterval?
    /// Last non-empty in-call assertion IDs per PID, for the back-to-back rule.
    var assertions: [pid_t: Set<UInt32>]
    /// The app had neither mic nor output at some point since it last held in-call assertions.
    var quietSinceAssertionsHeld = false
    /// The app used the mic or output at some point during the call. Calls the
    /// detector announced always were; a recording started by hand may not be yet.
    var everActive: Bool

    init(target: CallTarget, assertions: [pid_t: Set<UInt32>], everActive: Bool = true) {
        self.target = target
        self.assertions = assertions
        self.everActive = everActive
    }
}

/// Latest level observations; read relative to a session's start so no reset is needed between sessions.
private struct LevelHistory: Sendable {
    var lastLevelAt: TimeInterval?
    var lastSoundAt: TimeInterval?
    var lastSuspectAt: TimeInterval?

    struct Session {
        let levelsKnown: Bool
        let everHadSound: Bool
        let lastSoundAt: TimeInterval?
        let suspect: Bool
    }

    func session(_ rec: RecordingState) -> Session {
        let inSession = { (t: TimeInterval?) in t.map { $0 >= rec.startedAt } ?? false }
        return Session(levelsKnown: inSession(lastLevelAt) || rec.remoteEverHadSound,
                       everHadSound: inSession(lastSoundAt),
                       lastSoundAt: inSession(lastSoundAt) ? lastSoundAt : nil,
                       suspect: inSession(lastSuspectAt) || rec.suspectNoPermission)
    }
}

extension AppCatalog {
    /// The process FaceTime and relayed iPhone calls run in; the only target the Screen Sharing guard applies to.
    static let conferenceBundleID = "com.apple.avconferenced"
}

private extension DetectorAction {
    var isStart: Bool { if case .startRecording = self { true } else { false } }
}

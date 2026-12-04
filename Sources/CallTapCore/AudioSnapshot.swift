import CoreAudio
import Foundation

/// One Core Audio process object, as seen at one moment (§5.1).
public struct AudioProcessInfo: Sendable, Hashable, Codable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    /// Needed to attribute Chromium helper processes to their browser.
    public let parentPID: pid_t
    /// May be "" for command-line processes.
    public let bundleID: String
    /// `NSRunningApplication.localizedName`, or "".
    public let name: String
    /// `kAudioProcessPropertyIsRunningInput`.
    public let isUsingMic: Bool
    /// `kAudioProcessPropertyIsRunningOutput`.
    public let isOutputting: Bool

    public init(objectID: AudioObjectID, pid: pid_t, parentPID: pid_t, bundleID: String,
                name: String, isUsingMic: Bool, isOutputting: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.parentPID = parentPID
        self.bundleID = bundleID
        self.name = name
        self.isUsingMic = isUsingMic
        self.isOutputting = isOutputting
    }
}

/// An IOKit power assertion held by a process (`IOPMCopyAssertionsByProcess`).
public struct PowerAssertion: Sendable, Hashable, Codable {
    public let id: UInt32
    public let type: String   // e.g. "NoIdleSleepAssertion"
    public let name: String   // e.g. "WebRTC has active PeerConnections"
    public init(id: UInt32, type: String, name: String) {
        self.id = id
        self.type = type
        self.name = name
    }
}

/// What a browser hint source said about one browser process (§6.2).
public enum MeetingHint: Sendable, Hashable, Codable {
    /// Evidence of a live meeting, with where it came from.
    case meeting(source: HintSource, detail: String)
    /// Evidence of media playback that is not a meeting.
    case notAMeeting(source: HintSource, detail: String)

    public enum HintSource: String, Sendable, Codable {
        case powerAssertion, appleEvents, accessibility
    }
}

/// Everything detection looks at, captured once per evaluation (§5.1).
/// Encodable so that `calltap detect --replay` can read recorded JSONL.
public struct AudioSnapshot: Sendable, Codable {
    /// Monotonic seconds.
    public let time: TimeInterval
    public let processes: [AudioProcessInfo]
    public let screenSharingActive: Bool
    public let powerAssertions: [pid_t: [PowerAssertion]]
    /// Empty when unknown.
    public let meetingHints: [pid_t: MeetingHint]

    public init(time: TimeInterval, processes: [AudioProcessInfo], screenSharingActive: Bool = false,
                powerAssertions: [pid_t: [PowerAssertion]] = [:], meetingHints: [pid_t: MeetingHint] = [:]) {
        self.time = time
        self.processes = processes
        self.screenSharingActive = screenSharingActive
        self.powerAssertions = powerAssertions
        self.meetingHints = meetingHints
    }
}

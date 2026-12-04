import CallTapCore
import Foundation

/// Browser meeting hints, in order of preference (§6.2):
/// 1. power assertions (no permission), 2. tab URLs via Apple Events,
/// 3. window titles via Accessibility (opt-in).
public enum MeetingHints {
    /// The Chromium assertion name that marks a live WebRTC call.
    public static let webRTCAssertionName = "WebRTC has active PeerConnections"
    /// Assertion names that mean playback, not a meeting.
    public static let playbackAssertionNames = ["Playing audio", "Video Wake Lock"]

    /// Host patterns of meeting tabs; a URL matching one is a meeting hint.
    public static let meetingURLPatterns = [
        "meet.google.com/", "teams.microsoft.com/", "teams.live.com/",
        ".zoom.us/wc/", "app.slack.com/huddle", "whereby.com/", "meet.jit.si/",
    ]

    /// Hint from power assertions alone; nil when they say nothing.
    public static func fromPowerAssertions(_ assertions: [PowerAssertion]) -> MeetingHint? {
        if let a = assertions.first(where: { $0.name == webRTCAssertionName }) {
            return .meeting(source: .powerAssertion, detail: a.name)
        }
        if let a = assertions.first(where: { playbackAssertionNames.contains($0.name) }) {
            return .notAMeeting(source: .powerAssertion, detail: a.name)
        }
        return nil
    }
}

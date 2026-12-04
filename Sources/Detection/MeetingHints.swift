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
    /// `isMeetingURL` adds the per-service path checks (a Meet room code, Zoom's `/wc/`).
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

    /// Hint from the URLs of a browser's tabs (Apple Events); nil when no tab is a meeting.
    /// The detail is the host only, so no meeting code ends up in logs or traces.
    public static func fromTabURLs(_ urls: [String]) -> MeetingHint? {
        urls.first(where: isMeetingURL).map { .meeting(source: .appleEvents, detail: host(of: $0)) }
    }

    /// Hint from a browser's window titles and AX document URLs (Accessibility); nil when none is a meeting.
    public static func fromWindows(titles: [String], documents: [String]) -> MeetingHint? {
        if let url = documents.first(where: isMeetingURL) {
            return .meeting(source: .accessibility, detail: host(of: url))
        }
        return titles.contains(where: isMeetingTitle) ? .meeting(source: .accessibility, detail: "window title") : nil
    }

    /// Whether `url` is an in-meeting page, not just the service's landing page:
    /// Meet needs a room code, Zoom its web client, Slack a huddle path.
    public static func isMeetingURL(_ url: String) -> Bool {
        guard let parts = URLComponents(string: url), let host = parts.host?.lowercased() else { return false }
        let path = parts.path.lowercased()
        switch host {
        case "meet.google.com":
            return path.range(of: #"^/[a-z]{3}-[a-z]{4}-[a-z]{3}"#, options: .regularExpression) != nil
        case "teams.microsoft.com", "teams.live.com":
            // Teams web keeps calls inside its single-page app; with the mic
            // and output busy in the same browser an open Teams tab is enough.
            return true
        case "app.slack.com":
            return path.contains("huddle")
        case "meet.jit.si", "whereby.com":
            return path.count > 1
        default:
            return (host == "zoom.us" || host.hasSuffix(".zoom.us")) && path.hasPrefix("/wc/")
        }
    }

    /// Window titles that only a meeting page shows (active tab only, so a weaker hint than tab URLs).
    public static func isMeetingTitle(_ title: String) -> Bool {
        if title.range(of: #"\b[a-z]{3}-[a-z]{4}-[a-z]{3}\b"#, options: .regularExpression) != nil { return true }
        if title.hasPrefix("Meet – ") || title.hasPrefix("Meet - ") { return true }
        return ["Zoom Meeting", "Jitsi Meet", "Huddle"].contains { title.localizedCaseInsensitiveContains($0) }
    }

    private static func host(of url: String) -> String {
        URLComponents(string: url)?.host ?? "meeting tab"
    }

    /// One hint per process from several sources: any meeting hint wins over
    /// a not-a-meeting hint; among equals the earlier source in §6.2 order wins.
    static func strongest(_ hints: [MeetingHint]) -> MeetingHint? {
        hints.first { if case .meeting = $0 { true } else { false } } ?? hints.first
    }
}

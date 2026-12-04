import Foundation

/// One recognised stretch of speech in one track (§5.6).
public struct Segment: Sendable, Codable, Equatable {
    /// Seconds from the start of the track.
    public var start: Double
    public var end: Double
    public var text: String
    public var confidence: Float?

    public init(start: Double, end: Double, text: String, confidence: Float? = nil) {
        self.start = start
        self.end = end
        self.text = text
        self.confidence = confidence
    }
}

public enum Speaker: String, Sendable, Codable { case me, them }

/// The merged two-speaker transcript of a session.
public struct Transcript: Sendable, Codable, Equatable {
    public struct Line: Sendable, Codable, Equatable {
        public var speaker: Speaker
        public var segment: Segment
        public init(speaker: Speaker, segment: Segment) {
            self.speaker = speaker
            self.segment = segment
        }
    }

    public var lines: [Line]
    /// Me-segments dropped as echo of the remote side.
    public var echoDropped: Int

    public init(lines: [Line], echoDropped: Int = 0) {
        self.lines = lines
        self.echoDropped = echoDropped
    }
}

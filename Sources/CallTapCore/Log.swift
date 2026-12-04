import os

/// Loggers by category, all under the app's subsystem. Audio IO blocks must
/// not log; they hand events to a writer queue instead.
public enum Log {
    public static let capture = Logger(subsystem: CallTapIdentity.logSubsystem, category: "capture")
    public static let detection = Logger(subsystem: CallTapIdentity.logSubsystem, category: "detection")
    public static let library = Logger(subsystem: CallTapIdentity.logSubsystem, category: "library")
    public static let transcription = Logger(subsystem: CallTapIdentity.logSubsystem, category: "transcription")
    public static let summary = Logger(subsystem: CallTapIdentity.logSubsystem, category: "summary")
    public static let hooks = Logger(subsystem: CallTapIdentity.logSubsystem, category: "hooks")
    public static let session = Logger(subsystem: CallTapIdentity.logSubsystem, category: "session")
}

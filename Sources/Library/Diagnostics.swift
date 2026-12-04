import CallTapCore
import Foundation
import OSLog

/// Builds the zip a user attaches to a bug report (Settings › Advanced ›
/// Export diagnostics): every session's manifest, a list of the files in each
/// session folder (names and sizes only), this process's calltap log, basic
/// system info, and any extra files the caller adds (settings, queue state).
///
/// Audio, transcripts and summaries are never included. By default user
/// titles, tags and the hook's stderr are cleared too, since they often
/// carry names or call content.
public enum Diagnostics {
    public struct Options: Sendable {
        /// Clear `userTitle`, `tags` and `hook.stderrTail` in the exported manifests.
        public var redactUserText: Bool
        /// How far back to read this process's log.
        public var logWindow: TimeInterval
        /// More files to include under `extra/` (e.g. queue.json). Audio and
        /// Markdown files are refused by extension.
        public var extraFiles: [URL]

        public init(redactUserText: Bool = true, logWindow: TimeInterval = 24 * 3600, extraFiles: [URL] = []) {
            self.redactUserText = redactUserText
            self.logWindow = logWindow
            self.extraFiles = extraFiles
        }
    }

    /// Extensions never copied into a diagnostics archive: audio, and the
    /// Markdown transcripts and summaries.
    static let excludedExtensions: Set<String> = ["caf", "m4a", "wav", "aif", "aiff", "mp3", "md"]

    /// Writes the archive and returns its URL. If `destination` is an existing
    /// folder the archive is named `calltap-diagnostics-<time>.zip` inside it;
    /// otherwise `destination` is the archive's path (an existing file there is
    /// moved to the Trash first).
    public static func export(libraryRoot: URL, to destination: URL, options: Options = Options(),
                              trasher: Trasher = .system, now: Date = Date()) async throws -> URL {
        try await AudioWork.run { _ in
            try exportBlocking(libraryRoot: libraryRoot, destination: destination, options: options,
                               trasher: trasher, now: now)
        }
    }

    private static func exportBlocking(libraryRoot: URL, destination: URL, options: Options,
                                       trasher: Trasher, now: Date) throws -> URL {
        let fm = FileManager.default
        let stamp = stampFormatter.string(from: now)
        let name = "\(CallTapIdentity.name)-diagnostics-\(stamp)"
        let scratch = fm.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)")
        let staging = scratch.appendingPathComponent(name)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        // Our own scratch copy of manifests and logs, never user data.
        defer { try? fm.removeItem(at: scratch) }

        try stageManifests(from: libraryRoot, into: staging.appendingPathComponent("sessions"),
                           redact: options.redactUserText)
        try processLog(since: now.addingTimeInterval(-options.logWindow))
            .write(to: staging.appendingPathComponent("process-log.txt"), atomically: true, encoding: .utf8)
        try systemInfo(now: now)
            .write(to: staging.appendingPathComponent("system.txt"), atomically: true, encoding: .utf8)
        let extras = options.extraFiles.filter {
            !excludedExtensions.contains($0.pathExtension.lowercased()) && fm.fileExists(atPath: $0.path)
        }
        if !extras.isEmpty {
            let dir = staging.appendingPathComponent("extra")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for file in extras { try fm.copyItem(at: file, to: dir.appendingPathComponent(file.lastPathComponent)) }
        }

        var isDir: ObjCBool = false
        let target = fm.fileExists(atPath: destination.path, isDirectory: &isDir) && isDir.boolValue
            ? destination.appendingPathComponent("\(name).zip") : destination
        if fm.fileExists(atPath: target.path) { try trasher.trash(target) }
        try zip(staging, to: target)
        return target
    }

    /// `sessions/<folder>/session.json` and `sessions/<folder>/files.txt`.
    private static func stageManifests(from root: URL, into dir: URL, redact: Bool) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: root.path) else { return }
        let folders = try fm.contentsOfDirectory(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        for folder in folders {
            let out = dir.appendingPathComponent(folder.lastPathComponent)
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            let manifestURL = folder.appendingPathComponent(SessionStore.manifestName)
            if var manifest = try? SessionStore.readManifest(at: manifestURL) {
                if redact {
                    manifest.userTitle = nil
                    manifest.tags = []
                    // The user's hook may echo transcript lines, names or paths to stderr.
                    if let tail = manifest.hook?.stderrTail, !tail.isEmpty {
                        manifest.hook?.stderrTail = "(redacted, \(tail.utf8.count) bytes)"
                    }
                }
                try SessionStore.writeManifest(manifest, to: out.appendingPathComponent(SessionStore.manifestName))
            } else if fm.fileExists(atPath: manifestURL.path) {
                try "unreadable \(SessionStore.manifestName)\n"
                    .write(to: out.appendingPathComponent("manifest-error.txt"), atomically: true, encoding: .utf8)
            }
            try fileListing(of: folder)
                .write(to: out.appendingPathComponent("files.txt"), atomically: true, encoding: .utf8)
        }
    }

    /// One line per file: size in bytes, modification time, name (hidden files included).
    private static func fileListing(of folder: URL) throws -> String {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let iso = ISO8601DateFormatter()
        return files.map { url in
            let v = try? url.resourceValues(forKeys: Set(keys))
            let date = v?.contentModificationDate.map(iso.string(from:)) ?? "-"
            return "\(v?.fileSize ?? 0)\t\(date)\t\(url.lastPathComponent)"
        }.joined(separator: "\n") + "\n"
    }

    /// This process's log entries under the calltap subsystem.
    private static func processLog(since start: Date) -> String {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let predicate = NSPredicate(format: "subsystem == %@", CallTapIdentity.logSubsystem)
            let entries = try store.getEntries(at: store.position(date: start), matching: predicate)
            let iso = ISO8601DateFormatter()
            iso.formatOptions.insert(.withFractionalSeconds)
            let lines = entries.compactMap { $0 as? OSLogEntryLog }.map { e in
                "\(iso.string(from: e.date)) [\(e.category)] \(levelName(e.level)): \(e.composedMessage)"
            }
            return lines.isEmpty ? "(no calltap log entries in this process)\n" : lines.joined(separator: "\n") + "\n"
        } catch {
            return "log unavailable: \(error)\n"
        }
    }

    private static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        default: "other"
        }
    }

    private static func systemInfo(now: Date) -> String {
        let info = ProcessInfo.processInfo
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return """
            exported: \(ISO8601DateFormatter().string(from: now))
            app: \(bundle.bundleIdentifier ?? CallTapIdentity.name) \(version) (\(build))
            macOS: \(info.operatingSystemVersionString)
            model: \(hardwareModel())
            cpus: \(info.activeProcessorCount)
            memory: \(info.physicalMemory / 1_048_576) MB

            """
    }

    private static func hardwareModel() -> String {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Zips a folder with the system's own archiver: reading a directory
    /// through `NSFileCoordinator` with `.forUploading` yields a zip of it.
    private static func zip(_ folder: URL, to target: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading,
                                       error: &coordinationError) { zipped in
            do { try FileManager.default.copyItem(at: zipped, to: target) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()
}

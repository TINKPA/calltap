import CallTapCore
import Foundation

/// A session's folder on disk.
public struct SessionFolder: Sendable, Equatable {
    public let id: UUID
    public let url: URL
    public var manifestURL: URL { url.appendingPathComponent(SessionStore.manifestName) }
}

/// The library: one folder per session under a user-chosen root (§5.5).
/// Reads manifests only, never audio. Never deletes: removal goes through a
/// `Trasher` (the user's Trash in production).
///
/// Every manifest write is atomic (write to a temporary file, then rename), so
/// a crash or a reader never sees half a `session.json`. Read-modify-write
/// cycles are serialised by the actor and, across store instances that share
/// a root in one process, by a process-wide lock.
public actor SessionStore {
    public static let manifestName = "session.json"

    /// What changed in the library, for the UI to refresh.
    public enum Change: Sendable, Equatable {
        case created(UUID)
        case updated(UUID)
        case trashed(UUID)
        /// Something outside this store changed the root (Finder, sync,
        /// another instance). Re-read with `all()`.
        case external
    }

    public nonisolated let root: URL
    /// How this store discards folders and files; `Compressor` uses it too.
    public nonisolated let trasher: Trasher
    private var folders: [UUID: URL] = [:]
    private nonisolated let broadcaster: ChangeBroadcaster<Change>
    private nonisolated let watcher: FolderWatcher

    /// Serialises manifest read-modify-write across every store in the process.
    private static let manifestLock = NSLock()

    public init(root: URL) {
        self.init(root: root, trasher: .system)
    }

    /// - Parameter trasher: where removed items go; tests pass `Trasher.into(_:)`.
    public init(root: URL, trasher: Trasher) {
        self.root = root
        self.trasher = trasher
        let broadcaster = ChangeBroadcaster<Change>()
        self.broadcaster = broadcaster
        self.watcher = FolderWatcher(root: root) { broadcaster.send(.external) }
    }

    /// A fresh stream of library changes for one subscriber. The first
    /// subscription starts watching the root folder for external changes.
    public nonisolated var changes: AsyncStream<Change> {
        let stream = broadcaster.subscribe()
        watcher.startIfNeeded()
        return stream
    }

    // MARK: - Creating and listing

    /// Creates `<root>/<yyyy-MM-dd HHmm> <App>/` with a fresh manifest. Two
    /// sessions in the same minute get " 2", " 3", … suffixes.
    public func create(app: String, bundleID: String, detection: DetectionInfo,
                       startedAt: Date = Date()) throws -> SessionFolder {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let base = "\(Self.folderDate(startedAt)) \(Self.safeName(app))"
        var name = base
        var n = 2
        while true {
            let url = root.appendingPathComponent(name, isDirectory: true)
            watcher.noteOwnWrite(name)
            do {
                // Not intermediate: fails if the name is taken, even by another process.
                try fm.createDirectory(at: url, withIntermediateDirectories: false)
                break
            } catch CocoaError.fileWriteFileExists {
                name = "\(base) \(n)"
                n += 1
            }
        }
        let url = root.appendingPathComponent(name, isDirectory: true)
        let manifest = SessionManifest(app: app, bundleID: bundleID, startedAt: startedAt, detection: detection)
        let folder = SessionFolder(id: manifest.id, url: url)
        try write(manifest, to: folder)
        folders[manifest.id] = url
        broadcaster.send(.created(manifest.id))
        return folder
    }

    /// Every session's manifest, newest first. Folders without a readable
    /// manifest are skipped; if two folders carry the same id (a Finder
    /// copy), the first by name wins and the other is logged.
    public func all() throws -> [SessionManifest] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else {
            folders = [:]
            return []
        }
        let dirs = try fm.contentsOfDirectory(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var found: [UUID: URL] = [:]
        var result: [SessionManifest] = []
        for dir in dirs {
            guard let manifest = try? Self.readManifest(at: dir.appendingPathComponent(Self.manifestName))
            else { continue }
            if let first = found[manifest.id] {
                Log.library.warning("""
                    duplicate session id in \(dir.lastPathComponent, privacy: .public); \
                    keeping \(first.lastPathComponent, privacy: .public)
                    """)
                continue
            }
            found[manifest.id] = dir
            result.append(manifest)
        }
        folders = found
        return result.sorted { $0.startedAt > $1.startedAt }
    }

    public func folder(for id: UUID) throws -> SessionFolder {
        if let url = folders[id], FileManager.default.fileExists(atPath: url.path) {
            return SessionFolder(id: id, url: url)
        }
        _ = try all()
        guard let url = folders[id] else { throw CocoaError(.fileNoSuchFile) }
        return SessionFolder(id: id, url: url)
    }

    /// The current manifest of one session, read from disk.
    public func manifest(for id: UUID) throws -> SessionManifest {
        try Self.readManifest(at: folder(for: id).manifestURL)
    }

    // MARK: - Editing

    /// Read-modify-write of one manifest; the write is atomic.
    public func update(_ id: UUID, _ change: @Sendable (inout SessionManifest) -> Void) throws {
        let folder = try folder(for: id)
        try Self.manifestLock.withLock {
            var manifest = try Self.readManifest(at: folder.manifestURL)
            change(&manifest)
            try write(manifest, to: folder)
        }
        broadcaster.send(.updated(id))
    }

    /// Sets the title people see instead of "App · time". Blank clears it.
    public func setTitle(_ title: String?, for id: UUID) throws {
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        try update(id) { $0.userTitle = (cleaned?.isEmpty ?? true) ? nil : cleaned }
    }

    /// Replaces the tags. Tags are trimmed, blanks dropped, and duplicates
    /// (ignoring case) collapse to their first spelling.
    public func setTags(_ tags: [String], for id: UUID) throws {
        let cleaned = Self.normalizedTags(tags)
        try update(id) { $0.tags = cleaned }
    }

    public func addTag(_ tag: String, to id: UUID) throws {
        try update(id) { $0.tags = SessionStore.normalizedTags($0.tags + [tag]) }
    }

    public func removeTag(_ tag: String, from id: UUID) throws {
        let key = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try update(id) { $0.tags.removeAll { $0.lowercased() == key } }
    }

    // MARK: - Files

    /// The audio file of each track that exists on disk. Follows the manifest,
    /// and falls back to `<track>.m4a` / `<track>.caf` when the manifest is
    /// stale (e.g. a crash between compressing and updating it) or has no
    /// tracks yet (a recording in progress).
    public func audioFiles(for id: UUID) throws -> [TrackEntry.Name: URL] {
        let folder = try folder(for: id)
        let manifest = try Self.readManifest(at: folder.manifestURL)
        let fm = FileManager.default
        var result: [TrackEntry.Name: URL] = [:]
        for name in [TrackEntry.Name.remote, .mic] {
            let listed = manifest.tracks.first { $0.name == name }.map { [$0.file] } ?? []
            let candidates = listed + ["\(name.rawValue).m4a", "\(name.rawValue).caf"]
            if let file = candidates.first(where: { fm.fileExists(atPath: folder.url.appendingPathComponent($0).path) }) {
                result[name] = folder.url.appendingPathComponent(file)
            }
        }
        return result
    }

    /// Moves one file of a session (e.g. a superseded `transcript.md`) to the
    /// Trash. Refuses names that leave the folder. Missing files are a no-op.
    public func trashFile(named name: String, in id: UUID) throws {
        guard !name.isEmpty, !name.contains("/"), name != "..", name != Self.manifestName else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let url = try folder(for: id).url.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try trasher.trash(url)
        broadcaster.send(.updated(id))
    }

    /// Moves the session folder to the Trash. Never deletes.
    public func trash(_ id: UUID) throws {
        let folder = try folder(for: id)
        watcher.noteOwnWrite(folder.url.lastPathComponent)
        try trasher.trash(folder.url)
        folders[id] = nil
        broadcaster.send(.trashed(id))
    }

    // MARK: - Helpers

    private func write(_ manifest: SessionManifest, to folder: SessionFolder) throws {
        watcher.noteOwnWrite("\(folder.url.lastPathComponent)/\(Self.manifestName)")
        try Self.writeManifest(manifest, to: folder.manifestURL)
    }

    static func readManifest(at url: URL) throws -> SessionManifest {
        try SessionManifest.decoder.decode(SessionManifest.self, from: Data(contentsOf: url))
    }

    /// Atomic: a temporary file renamed over the old one.
    static func writeManifest(_ manifest: SessionManifest, to url: URL) throws {
        try SessionManifest.encoder.encode(manifest).write(to: url, options: .atomic)
    }

    static func normalizedTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for tag in tags {
            let t = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
            result.append(t)
        }
        return result
    }

    static func folderDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: date)
    }

    /// File-system-safe app name: no "/" or ":", no leading dot, trimmed.
    static func safeName(_ s: String) -> String {
        var cleaned = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        return cleaned.isEmpty ? "Call" : cleaned
    }
}

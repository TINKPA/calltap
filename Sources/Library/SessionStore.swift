import CallTapCore
import Foundation

/// A session's folder on disk.
public struct SessionFolder: Sendable, Equatable {
    public let id: UUID
    public let url: URL
    public var manifestURL: URL { url.appendingPathComponent(SessionStore.manifestName) }
}

/// The library: one folder per session under a user-chosen root (§5.5).
/// Reads manifests only, never audio. Never deletes: removal goes to the Trash.
public actor SessionStore {
    public static let manifestName = "session.json"

    public let root: URL
    private var folders: [UUID: URL] = [:]

    public init(root: URL) {
        self.root = root
    }

    /// Creates `<root>/<yyyy-MM-dd HHmm> <App>/` with a fresh manifest.
    public func create(app: String, bundleID: String, detection: DetectionInfo,
                       startedAt: Date = Date()) throws -> SessionFolder {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let base = "\(Self.folderDate(startedAt)) \(Self.safeName(app))"
        var url = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(base) \(n)", isDirectory: true)
            n += 1
        }
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        let manifest = SessionManifest(app: app, bundleID: bundleID, startedAt: startedAt, detection: detection)
        let folder = SessionFolder(id: manifest.id, url: url)
        try write(manifest, to: folder.manifestURL)
        folders[manifest.id] = url
        return folder
    }

    /// Every session's manifest, newest first. Folders without a readable manifest are skipped.
    public func all() throws -> [SessionManifest] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return [] }
        let dirs = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles])
        var result: [SessionManifest] = []
        for dir in dirs {
            let file = dir.appendingPathComponent(Self.manifestName)
            guard let data = try? Data(contentsOf: file),
                  let manifest = try? SessionManifest.decoder.decode(SessionManifest.self, from: data)
            else { continue }
            folders[manifest.id] = dir
            result.append(manifest)
        }
        return result.sorted { $0.startedAt > $1.startedAt }
    }

    public func folder(for id: UUID) throws -> SessionFolder {
        if folders[id] == nil { _ = try all() }
        guard let url = folders[id] else { throw CocoaError(.fileNoSuchFile) }
        return SessionFolder(id: id, url: url)
    }

    /// Read-modify-write of one manifest; the write is atomic.
    public func update(_ id: UUID, _ change: @Sendable (inout SessionManifest) -> Void) throws {
        let folder = try folder(for: id)
        var manifest = try SessionManifest.decoder.decode(SessionManifest.self,
                                                          from: Data(contentsOf: folder.manifestURL))
        change(&manifest)
        try write(manifest, to: folder.manifestURL)
    }

    /// Moves the session folder to the Trash. Never deletes.
    public func trash(_ id: UUID) throws {
        let folder = try folder(for: id)
        try FileManager.default.trashItem(at: folder.url, resultingItemURL: nil)
        folders[id] = nil
    }

    private func write(_ manifest: SessionManifest, to url: URL) throws {
        try SessionManifest.encoder.encode(manifest).write(to: url, options: .atomic)
    }

    static func folderDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: date)
    }

    /// File-system-safe app name: no "/" or ":", trimmed.
    static func safeName(_ s: String) -> String {
        let cleaned = s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Call" : cleaned
    }
}

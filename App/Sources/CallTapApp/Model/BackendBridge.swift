import CallTapCore
import Detection
import Foundation
import Library
import Recording

// The backend calls Settings › Advanced needs that `SessionController` does
// not offer yet. Each goes through `BackendBridge`, so switching to the
// controller's own API is a one-line change here:
// - `importLegacy` → `SessionController.importLegacy(from:)`
// - `detectionTrace` → the controller's `DetectionTraceBuffer`

/// What a prototype folder holds, counted before anything is written.
struct LegacyImportPreview: Equatable, Sendable {
    /// Prototype recordings without a `session.json`: what Import would add.
    var importable: Int
    /// Folders that already have a `session.json`.
    var alreadyImported: Int

    var isEmpty: Bool { importable == 0 }

    /// Counts subfolders that look like prototype recordings: a
    /// `<query>-<UTC time>` name and a remote or mic audio file inside.
    /// Reads names only, never audio, so it is quick on a large folder.
    static func scan(_ root: URL) throws -> LegacyImportPreview {
        let fm = FileManager.default
        let folders = try fm.contentsOfDirectory(at: root.resolvingSymlinksInPath(),
                                                 includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        var preview = LegacyImportPreview(importable: 0, alreadyImported: 0)
        for folder in folders {
            if fm.fileExists(atPath: folder.appendingPathComponent(SessionStore.manifestName).path) {
                preview.alreadyImported += 1
            } else if looksLikeRecording(folder) {
                preview.importable += 1
            }
        }
        return preview
    }

    static func looksLikeRecording(_ folder: URL) -> Bool {
        guard folder.lastPathComponent.range(of: folderNamePattern, options: .regularExpression) != nil
        else { return false }
        let files = ["remote.caf", "remote.m4a", "mic.caf", "mic.m4a"]
        return files.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// `<query>-yyyy-MM-ddTHH-mm-ssZ`, as `LegacyImporter` parses it.
    private static let folderNamePattern = #"^.+-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}Z$"#
}

@MainActor
enum BackendBridge {
    /// Writes a `session.json` into every prototype recording under `folder`,
    /// in place; audio is never moved. App names come from the user's catalog.
    static func importLegacy(_ controller: SessionController, from folder: URL) async throws
        -> LegacyImporter.Report {
        let catalog = AppCatalog.bundledOrEmpty.merged(userApps: controller.settings.value.userApps, denied: [])
        return try await LegacyImporter.importFolders(in: folder) { query in
            guard let entry = catalog.entry(forBundleID: query) else { return nil }
            return LegacyImporter.AppIdentity(name: entry.name, bundleID: query)
        }
    }

    /// What detection saw, as trace lines for a bug report. Until the
    /// controller keeps its own rolling buffer this is one snapshot taken now.
    static func detectionTrace(_ controller: SessionController) throws -> [TraceEntry] {
        var buffer = DetectionTraceBuffer()
        buffer.record(try AudioProcessMonitor().snapshotNow())
        return buffer.entries
    }
}

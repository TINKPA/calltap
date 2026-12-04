import AppKit
import CallTapCore
import Detection
import Foundation
import Library
import Recording
import UniformTypeIdentifiers

/// Settings › Advanced › Troubleshooting: the files a user attaches to a bug
/// report. Both go through a save panel; nothing is written without one.
@MainActor
enum Troubleshooting {
    /// "Export Diagnostics…": `Library.Diagnostics` zips every manifest, file
    /// listings, this process's log and system info; we add the settings
    /// (paths shortened to `~`), the permission states and the queue state.
    /// Audio, transcripts and summaries are never included.
    static func exportDiagnostics(model: AppModel) async throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(CallTapIdentity.name)-diagnostics-\(stamp()).zip"
        panel.allowedContentTypes = [.zip]
        panel.message = L("The archive holds settings, permission states, logs and the list of recordings. It never holds audio, transcripts or summaries.")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("calltap-diagnostics-extra-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }  // our own scratch files only
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let settingsFile = scratch.appendingPathComponent("settings.json")
        try encoder.encode(redacted(model.settings.value)).write(to: settingsFile)
        let permissionsFile = scratch.appendingPathComponent("permissions.json")
        try encoder.encode(model.permissions.items.map(PermissionRecord.init)).write(to: permissionsFile)

        let options = Diagnostics.Options(extraFiles: [settingsFile, permissionsFile, queueStateFile])
        let result = try await Diagnostics.export(libraryRoot: model.activeLibraryURL, to: url, options: options)
        Log.library.info("diagnostics exported")
        return result
    }

    /// "Save Detection Trace…": what call detection saw, as JSONL that
    /// `calltap detect --replay` and the incident fixtures read.
    static func saveDetectionTrace(model: AppModel) throws -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(CallTapIdentity.name)-trace-\(stamp()).jsonl"
        panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .json]
        panel.message = L("The trace lists the apps using audio and their sound levels. It holds no audio.")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try DetectionTrace.write(try BackendBridge.detectionTrace(model.controller), to: url)
        Log.detection.info("detection trace saved")
        return url
    }

    /// Settings with paths shortened to `~`, since they contain the user name.
    static func redacted(_ value: CallTapSettings) -> CallTapSettings {
        var s = value
        s.libraryPath = (s.libraryPath as NSString).abbreviatingWithTildeInPath
        s.hookPath = s.hookPath.map { ($0 as NSString).abbreviatingWithTildeInPath }
        return s
    }

    /// One permission row as plain data.
    struct PermissionRecord: Encodable, Equatable {
        var id: String
        var status: String
        var label: String?
        var detail: String?

        init(_ item: PermissionItem) {
            id = item.id
            status = String(describing: item.status)
            label = item.statusLabel
            detail = item.detail
        }
    }

    /// The post-processing queue's state, kept by `SessionController.live()`.
    static var queueStateFile: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? CallTapIdentity.appBundleID)
            .appendingPathComponent("queue.json")
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}

import AppKit
import CallTapCore
import Foundation
import Recording

/// "Export Diagnostics…": a plain JSON file a user can read before attaching
/// it to a bug report. It holds settings, permission states, versions and
/// session manifests (no audio, no transcripts, no summaries).
@MainActor
enum Diagnostics {
    struct Report: Encodable {
        var generatedAt = Date()
        var appVersion: String
        var macOS: String
        var settings: CallTapSettings
        var permissions: [Permission]
        var sessions: [SessionManifest]

        struct Permission: Encodable {
            var id: String
            var status: String
            var label: String?
            var detail: String?
        }
    }

    static func report(model: AppModel) -> Report {
        var settings = model.settings.value
        // Paths can contain the user's name; keep only their shape.
        settings.libraryPath = (settings.libraryPath as NSString).abbreviatingWithTildeInPath
        settings.hookPath = settings.hookPath.map { ($0 as NSString).abbreviatingWithTildeInPath }
        return Report(
            appVersion: model.updater.version,
            macOS: ProcessInfo.processInfo.operatingSystemVersionString,
            settings: settings,
            permissions: model.permissions.items.map {
                .init(id: $0.id, status: String(describing: $0.status), label: $0.statusLabel, detail: $0.detail)
            },
            sessions: Array(model.library.manifests.prefix(50)))
    }

    static func export(model: AppModel) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "CallTap Diagnostics \(Date().formatted(.iso8601.year().month().day())).json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(report(model: model)).write(to: url, options: .atomic)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

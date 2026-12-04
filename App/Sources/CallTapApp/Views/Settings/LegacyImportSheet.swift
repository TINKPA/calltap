import Library
import SwiftUI

/// Where "Import Recordings from the Prototype…" is, from the folder count to the result.
enum LegacyImportPhase: Equatable {
    /// Counted, nothing written yet: the dry run.
    case preview(LegacyImportPreview)
    case importing
    case finished(LegacyImportResult)
    case failed(String)
}

/// The importer's report, reduced to what the sheet shows.
struct LegacyImportResult: Equatable, Sendable {
    var imported: Int
    var alreadyImported: Int
    var skipped: Int

    init(imported: Int, alreadyImported: Int, skipped: Int) {
        self.imported = imported
        self.alreadyImported = alreadyImported
        self.skipped = skipped
    }

    init(_ report: LegacyImporter.Report) {
        self.init(imported: report.imported, alreadyImported: report.alreadyImported, skipped: report.skipped.count)
    }
}

/// Everything the import sheet shows, as plain values.
struct LegacyImportState: Equatable {
    var folder: URL
    var phase: LegacyImportPhase
    /// The chosen folder is not the library folder in use.
    var isOtherFolder: Bool
    /// Make the chosen folder the recordings folder (only offered when `isOtherFolder`).
    var useAsLibrary = true
    /// A restart is possible now (no recording open).
    var canRestart = true
}

struct LegacyImportActions {
    var setUseAsLibrary: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var start: () -> Void = {}
    var done: () -> Void = {}
    var restart: () -> Void = {}
}

/// The dry-run summary and result of importing prototype recordings.
struct LegacyImportSheet: View {
    let state: LegacyImportState
    let actions: LegacyImportActions

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon.name)
                    .font(.system(size: 34))
                    .foregroundStyle(icon.color)
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.headline(state))
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("legacyImport.headline")
                    Label {
                        Text((state.folder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(systemName: "folder")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("legacyImport.folder")
                    ForEach(Self.details(state), id: \.self) { line in
                        Text(line)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("legacyImport.details")
                }
            }
            if case .preview(let preview) = state.phase, !preview.isEmpty, state.isOtherFolder {
                Toggle(isOn: Binding(get: { state.useAsLibrary }, set: { actions.setUseAsLibrary($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Use this folder for recordings"))
                        Text(L("Imported recordings appear in the Library only if it uses this folder. CallTap switches when it restarts."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                .padding(.leading, 58)
                .accessibilityIdentifier("legacyImport.useAsLibrary")
            }
            if state.phase == .importing {
                ProgressView()
                    .progressViewStyle(.linear)
                    .padding(.leading, 58)
                    .accessibilityIdentifier("legacyImport.progress")
            }
            HStack {
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    @ViewBuilder
    private var buttons: some View {
        switch state.phase {
        case .preview(let preview):
            Button(L("Cancel"), action: actions.cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("legacyImport.cancel")
            Button(L("Import"), action: actions.start)
                .keyboardShortcut(.defaultAction)
                .disabled(preview.isEmpty)
                .accessibilityIdentifier("legacyImport.import")
        case .importing:
            Button(L("Stop"), action: actions.cancel)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("legacyImport.cancel")
        case .finished, .failed:
            if Self.offersRestart(state) {
                Button(L("Restart Later"), action: actions.done)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("legacyImport.done")
                Button(L("Restart Now"), action: actions.restart)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!state.canRestart)
                    .accessibilityIdentifier("legacyImport.restart")
            } else {
                Button(L("Done"), action: actions.done)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("legacyImport.done")
            }
        }
    }

    private var icon: (name: String, color: Color) {
        switch state.phase {
        case .preview(let p) where p.isEmpty: ("tray", .secondary)
        case .preview, .importing: ("tray.and.arrow.down.fill", .accentColor)
        case .finished(let r) where r.skipped == 0: ("checkmark.circle.fill", .green)
        case .finished: ("exclamationmark.triangle.fill", .orange)
        case .failed: ("xmark.circle.fill", .red)
        }
    }

    /// The import switched the recordings folder, which needs a restart.
    static func offersRestart(_ s: LegacyImportState) -> Bool {
        guard s.isOtherFolder, s.useAsLibrary, case .finished(let report) = s.phase else { return false }
        return report.imported + report.alreadyImported > 0
    }

    static func headline(_ s: LegacyImportState) -> String {
        switch s.phase {
        case .preview(let p):
            switch p.importable {
            case 0: L("No new prototype recordings in this folder")
            case 1: L("1 recording to import")
            default: L("\(String(p.importable)) recordings to import")
            }
        case .importing: L("Importing recordings…")
        case .finished(let r):
            switch r.imported {
            case 0: L("No recordings were imported")
            case 1: L("Imported 1 recording")
            default: L("Imported \(String(r.imported)) recordings")
            }
        case .failed: L("The recordings could not be imported")
        }
    }

    static func details(_ s: LegacyImportState) -> [String] {
        switch s.phase {
        case .preview(let p):
            var lines: [String] = []
            if p.alreadyImported > 0 {
                lines.append(L("\(String(p.alreadyImported)) already in the Library."))
            }
            lines.append(p.isEmpty
                ? L("Choose the folder the prototype saved its recordings in. Each recording is a folder named after the app and the time, with remote and mic audio inside.")
                : L("Audio stays where it is. CallTap only writes a session.json into each recording's folder."))
            return lines
        case .importing:
            return [L("Reading the length and level of each track. This can take a minute for many recordings.")]
        case .finished(let r):
            var lines: [String] = []
            if r.alreadyImported > 0 {
                lines.append(L("\(String(r.alreadyImported)) were already in the Library."))
            }
            if r.skipped > 0 {
                lines.append(L("\(String(r.skipped)) skipped: no audio, still being written, or an unreadable file."))
            }
            if offersRestart(s) {
                lines.append(L("CallTap switches to this folder when it restarts."))
            }
            return lines
        case .failed(let message):
            return [message]
        }
    }
}

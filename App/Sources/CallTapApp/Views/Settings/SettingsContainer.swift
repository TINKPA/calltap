import AppKit
import Detection
import Recording
import SwiftUI
import UniformTypeIdentifiers

/// The Settings scene: toolbar tabs, each pane bound to the live models.
struct SettingsContainer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionCenter
    @ObservedObject var updater: UpdaterModel
    @State private var locales: [String] = TranscriptionLocales.fallback
    @State private var hookTest: HookTestState = .idle
    @State private var exporting = false
    @State private var legacyImport: LegacyImportState?
    @State private var importTask: Task<Void, Never>?
    @State private var failure: String?
    private let catalogApps = AppCatalog.bundledOrEmpty.apps

    var body: some View {
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                pane(tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
                    .accessibilityIdentifier("settings.\(tab.rawValue)")
            }
        }
        .frame(width: 640, height: 600)
        .onAppear { permissions.beginLiveUpdates() }
        .onDisappear { permissions.endLiveUpdates() }
        .task { locales = await TranscriptionLocales.available() }
        .sheet(isPresented: Binding(get: { legacyImport != nil }, set: { if !$0 { closeLegacyImport() } })) {
            if let legacyImport {
                LegacyImportSheet(state: legacyImport, actions: legacyImportActions)
                    .interactiveDismissDisabled(legacyImport.phase == .importing)
            }
        }
        .alert(L("Something Went Wrong"), isPresented: Binding(get: { failure != nil },
                                                               set: { if !$0 { failure = nil } })) {
            Button(L("OK")) { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }

    private func perform(_ action: PermissionAction, _ kind: PermissionKind) {
        Task { await permissions.perform(action, on: kind) }
    }

    @ViewBuilder
    private func pane(_ tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            GeneralPane(settings: $settings.value, launchAtLogin: permissions.item(.launchAtLogin),
                        setLaunchAtLogin: { permissions.setLaunchAtLogin($0) },
                        openLoginItems: { SystemSettingsPane.loginItems.open() },
                        chooseFolder: chooseLibraryFolder,
                        revealFolder: revealLibraryFolder,
                        libraryChangePending: model.libraryChangePending)
        case .permissions:
            PermissionsPane(items: permissions.items, actionError: permissions.actionError, perform: perform)
        case .apps:
            AppsPane(settings: $settings.value, catalogApps: catalogApps, addApp: addApp)
        case .browsers:
            BrowsersPane(settings: $settings.value,
                         browserItems: permissions.items.filter {
                             if case .automation = $0.kind { true } else { false }
                         },
                         accessibilityItem: permissions.item(.accessibility), perform: perform)
        case .transcription:
            TranscriptionPane(settings: $settings.value, locales: locales,
                              modelItem: permissions.item(.speechModel),
                              speechItem: permissions.item(.speechRecognition), perform: perform)
        case .summary:
            SummaryPane(settings: $settings.value, intelligenceItem: permissions.item(.appleIntelligence),
                        perform: perform)
        case .hook:
            HookPane(hookPath: settings.value.hookPath, test: hookTest, choose: chooseHook,
                     remove: { settings.value.hookPath = nil; hookTest = .idle },
                     reveal: {
                         if let path = settings.value.hookPath {
                             NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                         }
                     },
                     runTest: runHookTest)
        case .updates:
            UpdatesPane(version: updater.version, automaticChecks: updater.automaticChecks,
                        lastCheck: updater.lastCheck, error: updater.error,
                        setAutomaticChecks: { on in
                            updater.setAutomaticChecks(on)
                            settings.value.automaticUpdateChecks = on
                        },
                        checkNow: updater.checkForUpdates)
        case .advanced:
            AdvancedPane(tuning: $settings.value.tuning,
                         exporting: exporting,
                         exportDiagnostics: exportDiagnostics,
                         saveTrace: saveTrace,
                         importLegacy: chooseLegacyFolder,
                         checkPermissions: {
                             model.settingsTab = .permissions
                             Task { await permissions.runSystemAudioTest() }
                         },
                         showOnboarding: model.resetOnboarding)
        }
    }

    // MARK: Troubleshooting

    private func exportDiagnostics() {
        exporting = true
        Task {
            defer { exporting = false }
            do {
                if let url = try await Troubleshooting.exportDiagnostics(model: model) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            } catch {
                failure = L("The diagnostics archive could not be written: \(error.localizedDescription)")
            }
        }
    }

    private func saveTrace() {
        do {
            if let url = try Troubleshooting.saveDetectionTrace(model: model) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } catch {
            failure = L("The detection trace could not be saved: \(error.localizedDescription)")
        }
    }

    // MARK: Import from the prototype

    private func chooseLegacyFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = L("Choose")
        panel.message = L("Choose the folder the prototype saved its recordings in. Nothing is changed until you click Import.")
        panel.directoryURL = model.activeLibraryURL
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let preview = try LegacyImportPreview.scan(folder)
            let other = folder.standardizedFileURL.path != model.activeLibraryURL.standardizedFileURL.path
            legacyImport = LegacyImportState(folder: folder, phase: .preview(preview), isOtherFolder: other)
        } catch {
            failure = L("The folder could not be read: \(error.localizedDescription)")
        }
    }

    private var legacyImportActions: LegacyImportActions {
        LegacyImportActions(
            setUseAsLibrary: { legacyImport?.useAsLibrary = $0 },
            cancel: closeLegacyImport,
            start: startLegacyImport,
            done: closeLegacyImport)
    }

    private func startLegacyImport() {
        guard let state = legacyImport else { return }
        legacyImport?.phase = .importing
        importTask = Task {
            let phase: LegacyImportPhase
            do {
                let report = try await model.controller.importLegacy(from: state.folder)
                phase = .finished(LegacyImportResult(report))
            } catch is CancellationError {
                return
            } catch {
                phase = .failed(error.localizedDescription)
            }
            guard var current = legacyImport, current.folder == state.folder else { return }
            current.phase = phase
            current.callInProgress = !LiveStatus(model.controller.state).isQuiet
            // Switch only when the sheet says so: something was imported to show.
            if LegacyImportSheet.switchedLibrary(current) {
                settings.value.libraryPath = state.folder.path
            }
            legacyImport = current
            if !state.isOtherFolder { await model.library.reload() }
        }
    }

    private func closeLegacyImport() {
        importTask?.cancel()
        importTask = nil
        legacyImport = nil
    }

    // MARK: Pickers

    private func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        panel.message = L("Choose the folder CallTap saves recordings in.")
        panel.directoryURL = URL(fileURLWithPath: (settings.value.libraryPath as NSString).expandingTildeInPath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.value.libraryPath = url.path
    }

    private func revealLibraryFolder() {
        let url = URL(fileURLWithPath: (settings.value.libraryPath as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func chooseHook() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = L("Choose")
        panel.message = L("Choose an executable script. It runs after each recording is processed.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.value.hookPath = url.path
        hookTest = .idle
    }

    private func runHookTest() {
        guard let path = settings.value.hookPath else { return }
        hookTest = .running
        Task { hookTest = await HookTester.run(executable: URL(fileURLWithPath: path)) }
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L("Add")
        panel.message = L("Choose an app that makes calls. CallTap records it when it plays sound and uses the microphone.")
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
              let id = bundle.bundleIdentifier else { return }
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        UserApps.add(bundleID: id, name: name, to: &settings.value, catalog: catalogApps)
    }
}

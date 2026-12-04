import AppKit
import CallTapCore
import Combine
import Recording
import SwiftUI

/// Settings tabs, in toolbar order.
enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general, permissions, apps, browsers, transcription, summary, hook, updates, advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("General")
        case .permissions: L("Permissions")
        case .apps: L("Apps")
        case .browsers: L("Browsers")
        case .transcription: L("Transcription")
        case .summary: L("Summary")
        case .hook: L("Hook")
        case .updates: L("Updates")
        case .advanced: L("Advanced")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .permissions: "hand.raised"
        case .apps: "square.grid.2x2"
        case .browsers: "globe"
        case .transcription: "captions.bubble"
        case .summary: "text.alignleft"
        case .hook: "terminal"
        case .updates: "arrow.triangle.2.circlepath"
        case .advanced: "slider.horizontal.3"
        }
    }
}

/// Identifiers of the SwiftUI window scenes.
enum WindowID {
    static let library = "library"
    static let onboarding = "onboarding"
}

/// Composition root: owns the long-lived models and wires them together.
/// Views get what they need from here through thin containers.
@MainActor
final class AppModel: ObservableObject {
    /// The recording pipeline (`SessionController.live()`): settings, the
    /// library at `settings.libraryPath`, the catalog, the monitor and the queue.
    let controller: SessionController
    let permissions: PermissionCenter
    let updater: UpdaterModel
    let library = LibraryModel()
    let notifier = Notifier()
    @Published var settingsTab: SettingsTab = .general

    /// Captured from the menu bar label (the one view alive from launch), so
    /// code outside views can open windows.
    var openWindow: OpenWindowAction?
    /// Captured likewise, for "Settings…" from outside a view.
    var openSettings: OpenSettingsAction?

    private var promptPanel: PromptPanelController?
    private var cancellables: Set<AnyCancellable> = []
    private var started = false

    init(controller: SessionController = .live()) {
        self.controller = controller
        // `live()` opened the store at this path a moment ago.
        activeLibraryURL = controller.settings.value.libraryURL
        permissions = PermissionCenter(probes: LivePermissionProbes(), settings: controller.settings)
        updater = UpdaterModel(automaticChecks: controller.settings.value.automaticUpdateChecks)
    }

    /// The one settings store; the controller and every view share it.
    var settings: SettingsStore { controller.settings }

    /// The library folder the running pipeline uses. The store fixes its root
    /// at launch, so a folder chosen in Settings applies after a restart.
    let activeLibraryURL: URL

    /// Settings name a different library folder than the one in use.
    var libraryChangePending: Bool {
        settings.value.libraryURL.standardizedFileURL.path != activeLibraryURL.standardizedFileURL.path
    }

    /// Called once, when the menu bar label first appears.
    func start() {
        guard !started else { return }
        started = true
        Log.session.info("app started, library \(self.activeLibraryURL.lastPathComponent, privacy: .public)")
        library.bind(store: controller.store, queue: controller.queue)
        library.onFinished = { [weak self] item in self?.notifier.sessionReady(item) }
        notifier.onOpen = { [weak self] in self?.showLibrary() }
        promptPanel = PromptPanelController(model: self)
        observeController()
        // Re-publish settings so containers observing AppModel see a new library path.
        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        controller.startListening()
        Task { await permissions.refresh() }
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--demo-prompt") {
            promptPanel?.showDemo(i + 1 < args.count ? args[i + 1] : "ask")
        } else if let i = args.firstIndex(of: "--show"), i + 1 < args.count {
            show(args[i + 1])
        } else if !settings.value.onboardingCompleted {
            showOnboarding()
        }
    }

    private func observeController() {
        controller.$state
            .removeDuplicates()
            .sink { [weak self] state in self?.controllerStateChanged(state) }
            .store(in: &cancellables)
        controller.$showSystemAudioAlert
            .filter { $0 }
            .sink { [weak self] _ in self?.presentSystemAudioAlert() }
            .store(in: &cancellables)
        // Re-publish so containers observing AppModel redraw on controller changes.
        controller.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    private func controllerStateChanged(_ state: SessionController.State) {
        Log.session.info("state \(LiveStatus(state).logName, privacy: .public)")
        switch state {
        case .pending(let s), .recording(let s): library.liveSessionID = s.id
        default:
            if library.liveSessionID != nil {
                library.liveSessionID = nil
                Task { await library.reload() }
            }
        }
        promptPanel?.update(for: state, mode: settings.value.startMode)
    }

    // MARK: Commands used by menus and panels

    var isListening: Bool { controller.state != .idle }

    func toggleDetection() {
        if controller.state == .idle {
            controller.startListening()
        } else {
            controller.stopListening()
        }
    }

    /// No recording is open, so a restart loses nothing.
    var canRelaunch: Bool { LiveStatus(controller.state).isQuiet }

    /// Quits and opens the app again, e.g. to switch to a new library folder.
    /// The new instance starts only after this one has exited, so two
    /// detectors never run at once.
    func relaunch() {
        guard canRelaunch else { return }
        let pid = ProcessInfo.processInfo.processIdentifier
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                          Bundle.main.bundleURL.path]
        do {
            try task.run()
            NSApp.terminate(nil)
        } catch {
            Log.session.error("relaunch failed: \(String(describing: error), privacy: .public)")
        }
    }

    func showLibrary() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: WindowID.library)
    }

    func showOnboarding() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow?(id: WindowID.onboarding)
    }

    func showSettings(_ tab: SettingsTab? = nil) {
        if let tab { settingsTab = tab }
        NSApp.activate(ignoringOtherApps: true)
        openSettings?()
    }

    /// `--show library[.<session id>]|onboarding|settings[.<tab>]` opens a
    /// window at launch, for UI tests and screenshots (App/UITEST.md).
    func show(_ screen: String) {
        if screen.hasPrefix("library."), let id = UUID(uuidString: String(screen.dropFirst(8))) {
            library.selection = id
            showLibrary()
            return
        }
        switch screen {
        case "library": showLibrary()
        case "onboarding": showOnboarding()
        case "settings": showSettings()
        default:
            if screen.hasPrefix("settings."), let tab = SettingsTab(rawValue: String(screen.dropFirst(9))) {
                showSettings(tab)
            } else {
                Log.session.error("--show: unknown screen \(screen, privacy: .public)")
            }
        }
    }

    func finishOnboarding() {
        settings.value.onboardingCompleted = true
    }

    func resetOnboarding() {
        settings.value.onboardingCompleted = false
        showOnboarding()
    }

    /// §6.1 rule 7: one alert per launch when the remote side records as exact zeros.
    private func presentSystemAudioAlert() {
        controller.showSystemAudioAlert = false
        let alert = NSAlert()
        alert.messageText = L("The other side is recording as silence")
        alert.informativeText = L("CallTap may not be allowed to record system audio. Turn on CallTap in System Settings › Privacy & Security › Screen & System Audio Recording. This recording will be kept.")
        alert.addButton(withTitle: L("Open System Settings"))
        alert.addButton(withTitle: L("Not Now"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { SystemSettingsPane.systemAudio.open() }
    }
}

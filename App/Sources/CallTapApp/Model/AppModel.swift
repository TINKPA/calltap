import AppKit
import CallTapCore
import Combine
import Detection
import Library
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

    init(controller: SessionController = AppModel.makeController()) {
        self.controller = controller
        activeLibraryURL = controller.store.root
        permissions = PermissionCenter(probes: LivePermissionProbes(), settings: controller.settings)
        updater = UpdaterModel(automaticChecks: controller.settings.value.automaticUpdateChecks)
    }

    /// The live pipeline; DEBUG builds can script a call instead
    /// (`--simulate-call <bundle ID> [seconds] [delay]`, App/UITEST.md).
    static func makeController() -> SessionController {
        #if DEBUG
        if let simulation = SessionController.Simulation(arguments: CommandLine.arguments) {
            return .simulated(simulation)
        }
        #endif
        return .live()
    }

    /// The one settings store; the controller and every view share it.
    var settings: SettingsStore { controller.settings }

    /// The library folder the running pipeline uses. Follows `controller.store`,
    /// which moves to a folder chosen in Settings as soon as no call is being recorded.
    @Published private(set) var activeLibraryURL: URL

    /// Settings name a different library folder than the one in use: the
    /// switch waits for the call being recorded to end.
    var libraryChangePending: Bool {
        Self.isPendingSwitch(settings: settings.value.libraryURL, active: activeLibraryURL)
    }

    nonisolated static func isPendingSwitch(settings: URL, active: URL) -> Bool {
        settings.standardizedFileURL.path != active.standardizedFileURL.path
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
        // Nothing is recorded before the user has read the consent notice and
        // chosen a library in onboarding; `finishOnboarding()` starts detection then.
        if settings.value.onboardingCompleted { setDetection(true) }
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
        // A library folder chosen in Settings: the controller swapped its store.
        controller.$store
            .dropFirst()
            .sink { [weak self] store in self?.libraryChanged(to: store) }
            .store(in: &cancellables)
        controller.$automationConsentNeeded
            .compactMap { $0 }
            .sink { [weak self] bundleID in self?.askAutomation(for: bundleID) }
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

    private func libraryChanged(to store: SessionStore) {
        activeLibraryURL = store.root
        Log.session.info("library is now \(store.root.lastPathComponent, privacy: .public)")
        library.selection = nil
        library.bind(store: store, queue: controller.queue)
    }

    /// §6.2 hint 2: a browser is in a call and its tabs could tell a meeting
    /// from a video once the user allows Automation. macOS asks once; the
    /// answer is kept by the system, so the request is not repeated.
    private func askAutomation(for bundleID: String) {
        Task {
            let answer = await AudioProcessMonitor.requestAutomationPermission(for: bundleID)
            Log.detection.info("automation for \(bundleID, privacy: .public): \(String(describing: answer), privacy: .public)")
            if controller.automationConsentNeeded == bundleID { controller.automationConsentNeeded = nil }
            await permissions.refresh()
        }
    }

    private var lastControllerState: SessionController.State?

    private func controllerStateChanged(_ state: SessionController.State) {
        Log.session.info("state \(LiveStatus(state).logName, privacy: .public)")
        switch state {
        case .pending(let s), .recording(let s):
            // The new session folder exists now: list it ("Recording") in the menu and the Library.
            if library.liveSessionID != s.id {
                library.liveSessionID = s.id
                Task { await library.reload() }
            }
        case .listening where lastControllerState == .finishing, .idle where lastControllerState == .finishing:
            // The folder was moved to the Trash (discarded, too short) or
            // queued only after `.finishing` began: list what is there now.
            library.liveSessionID = nil
            Task { await library.reload() }
        default:
            if library.liveSessionID != nil {
                library.liveSessionID = nil
                Task { await library.reload() }
            }
        }
        lastControllerState = state
        promptPanel?.update(for: state, mode: settings.value.startMode)
    }

    // MARK: Commands used by menus and panels

    /// The menu's "Detect calls" switch. Kept here because the controller's
    /// state cannot show it while recording: pausing then leaves the
    /// recording running (`.recording`) with detection already off.
    @Published private(set) var detectionOn = false

    func setDetection(_ on: Bool) {
        if on {
            let wasIdle = controller.state == .idle
            controller.startListening()
            // A monitor that cannot start leaves the controller idle, with `lastError` set.
            detectionOn = !(wasIdle && controller.state == .idle)
        } else {
            controller.stopListening()
            detectionOn = false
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
        let firstTime = !settings.value.onboardingCompleted
        settings.value.onboardingCompleted = true
        // Only the first run starts detection; "Show Welcome Again" leaves it as it is.
        if firstTime, !detectionOn { setDetection(true) }
    }

    /// "Show Welcome Again": opens the window; detection and the
    /// first-run flag stay as they are.
    func resetOnboarding() {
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

import AppKit
import CallTapCore
import Combine
import Foundation
import Recording

/// The one place that knows the state of every permission CallTap needs.
///
/// Refreshes when the app becomes active and every 2 s while any view that
/// shows permissions is on screen (views call `beginLiveUpdates` /
/// `endLiveUpdates`), because users flip switches in System Settings and
/// expect to see the change without reopening the window.
@MainActor
final class PermissionCenter: ObservableObject {
    @Published private(set) var items: [PermissionItem] = []
    @Published private(set) var lastSelfTest: SelfTestRecord?
    @Published private(set) var selfTestRunning = false
    @Published private(set) var modelDownload: ModelDownloadState = .idle
    /// Last error from an action (login item registration etc.), shown inline.
    @Published var actionError: String?

    static let selfTestDefaultsKey = CallTapIdentity.bundleIDPrefix + ".systemAudioSelfTest"
    static let refreshInterval: TimeInterval = 2

    private let probes: any PermissionProbing
    private let settings: SettingsStore
    private let defaults: UserDefaults
    private var lastReadings: PermissionReadings?
    private var liveViewers = 0
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var settingsObserver: AnyCancellable?

    init(probes: any PermissionProbing, settings: SettingsStore, defaults: UserDefaults = .standard) {
        self.probes = probes
        self.settings = settings
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.selfTestDefaultsKey) {
            lastSelfTest = try? JSONDecoder().decode(SelfTestRecord.self, from: data)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        })
        // Context (language, toggles) changes what a reading means; re-map at once.
        settingsObserver = settings.$value.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.refreshSoon() }
        }
    }

    /// Items that stop recording from working.
    var missingRequired: [PermissionItem] { items.filter(\.blocksRecording) }

    func item(_ kind: PermissionKind) -> PermissionItem? { items.first { $0.kind == kind } }

    var context: PermissionContext {
        let s = settings.value
        return PermissionContext(
            transcriptionEnabled: s.transcriptionEnabled, summaryEnabled: s.summaryEnabled,
            accessibilityHints: s.browserAccessibilityHints,
            languageName: Self.languageName(s.transcriptionLocale),
            lastSelfTest: lastSelfTest, selfTestRunning: selfTestRunning, modelDownload: modelDownload)
    }

    static func languageName(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    // MARK: Refresh

    /// macOS asks for notifications with a banner in Notification Center and
    /// reports "denied" until the user answers it, so right after asking the
    /// row says where the question is instead of only "Not allowed".
    private var notificationsAskedThisLaunch = false
    static let notificationsAskedHint =
        L("macOS asked in Notification Center: click Allow on the CallTap notification there. If you dismissed it, use Open System Settings.")

    func refresh() async {
        let readings = await probes.read(locale: Locale(identifier: settings.value.transcriptionLocale))
        lastReadings = readings
        remap()
    }

    private func refreshSoon() { Task { await refresh() } }

    /// Recomputes rows from the last readings without asking the system again.
    private func remap() {
        guard let lastReadings else { return }
        var mapped = PermissionMapper.items(lastReadings, context)
        if notificationsAskedThisLaunch,
           let i = mapped.firstIndex(where: { $0.kind == .notifications && $0.status == .denied }) {
            mapped[i].detail = Self.notificationsAskedHint
        }
        guard mapped != items else { return }
        let changed = mapped.filter { new in items.first { $0.id == new.id }?.status != new.status }
        if !changed.isEmpty {
            let summary = changed.map { "\($0.id)=\(String(describing: $0.status))" }.joined(separator: " ")
            Log.session.info("permissions: \(summary, privacy: .public)")
        }
        items = mapped
    }

    func beginLiveUpdates() {
        liveViewers += 1
        refreshSoon()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }
    }

    func endLiveUpdates() {
        liveViewers = max(0, liveViewers - 1)
        if liveViewers == 0 { timer?.invalidate(); timer = nil }
    }

    // MARK: Actions

    func perform(_ action: PermissionAction, on kind: PermissionKind) async {
        actionError = nil
        switch (action, kind) {
        case (.openSettings, _):
            item(kind)?.settingsPane?.open()
        case (.runTest, .systemAudio), (.request, .systemAudio):
            await runSystemAudioTest()
        case (.download, .speechModel), (.request, .speechModel):
            await downloadSpeechModel()
        case (.openApp, .automation(let id)):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            }
        case (.request, .microphone): await probes.requestMicrophone()
        case (.request, .notifications):
            notificationsAskedThisLaunch = true
            await probes.requestNotifications()
        case (.request, .speechRecognition): await probes.requestSpeechRecognition()
        case (.request, .automation(let id)): await probes.requestAutomation(browserID: id)
        case (.request, .accessibility): probes.promptAccessibility()
        case (.request, .launchAtLogin): setLaunchAtLogin(true)
        default: break
        }
        await refresh()
    }

    /// Registers or unregisters the login item and mirrors the choice into settings.
    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try probes.registerLoginItem() } else { try probes.unregisterLoginItem() }
            settings.value.launchAtLogin = on
        } catch {
            actionError = on
                ? L("Move CallTap to the Applications folder to start it at login.") + " (\(error.localizedDescription))"
                : error.localizedDescription
        }
        refreshSoon()
    }

    func runSystemAudioTest() async {
        guard !selfTestRunning else { return }
        selfTestRunning = true
        remap()
        let outcome = await probes.runSystemAudioTest()
        let record = SelfTestRecord(outcome: outcome, date: Date())
        lastSelfTest = record
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.selfTestDefaultsKey) }
        selfTestRunning = false
        await refresh()
    }

    /// Downloads only when the user asked (button in Settings or onboarding).
    /// Progress is shown in whole percent, so finer reports are dropped.
    func downloadSpeechModel() async {
        guard !modelDownload.isDownloading else { return }
        modelDownload = .downloading(fraction: nil)
        remap()
        let locale = Locale(identifier: settings.value.transcriptionLocale)
        Log.transcription.info("speech model download started for \(locale.identifier, privacy: .public)")
        do {
            try await probes.downloadSpeechModel(locale: locale) { [weak self] fraction in
                Task { @MainActor in self?.downloadProgressed(fraction) }
            }
            modelDownload = .idle
            Log.transcription.info("speech model download finished")
        } catch {
            modelDownload = .failed(error.localizedDescription)
            Log.transcription.error("speech model download failed: \(error.localizedDescription, privacy: .public)")
        }
        await refresh()
    }

    private func downloadProgressed(_ fraction: Double) {
        guard case .downloading(let old) = modelDownload else { return }
        let clamped = min(1, max(0, fraction))
        if let old, (clamped * 100).rounded(.down) == (old * 100).rounded(.down) { return }
        modelDownload = .downloading(fraction: clamped)
        remap()
    }
}

import AppKit
import Sparkle

/// Sparkle behind a small observable surface.
///
/// The updater starts only when automatic checks are on or the user clicks
/// Check for Updates, because starting it is what contacts the network and
/// §11 promises no network without opt-in.
@MainActor
final class UpdaterModel: ObservableObject {
    @Published private(set) var started = false
    @Published private(set) var automaticChecks: Bool
    @Published private(set) var lastCheck: Date?
    @Published private(set) var error: String?

    private let controller: SPUStandardUpdaterController
    /// Sparkle sets the date when a check finishes, not when it starts.
    private var lastCheckObservation: NSKeyValueObservation?

    init(automaticChecks: Bool) {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                  userDriverDelegate: nil)
        self.automaticChecks = automaticChecks
        lastCheckObservation = controller.updater.observe(\.lastUpdateCheckDate, options: [.initial]) { [weak self] updater, _ in
            let date = updater.lastUpdateCheckDate
            Task { @MainActor in self?.lastCheck = date }
        }
        if !Self.isConfigured { error = Self.notConfiguredMessage }
        if automaticChecks { start() }
    }

    var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(short) (\(build))"
    }

    /// A build signed for release carries the Sparkle public key; a local or
    /// ad-hoc build does not, and Sparkle would only show a cryptic error.
    static var isConfigured: Bool {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        return !key.trimmingCharacters(in: .whitespaces).isEmpty
    }

    static let notConfiguredMessage =
        L("Automatic updates are not set up in this build. Download new versions from the project's GitHub Releases page.")

    @discardableResult
    private func start() -> Bool {
        guard !started else { return true }
        guard Self.isConfigured else {
            error = Self.notConfiguredMessage
            return false
        }
        do {
            try controller.updater.start()
            started = true
            error = nil
            controller.updater.automaticallyChecksForUpdates = automaticChecks
            lastCheck = controller.updater.lastUpdateCheckDate
        } catch {
            self.error = error.localizedDescription
        }
        return started
    }

    func checkForUpdates() {
        guard start() else {
            let alert = NSAlert()
            alert.messageText = L("Can't Check for Updates")
            alert.informativeText = error ?? Self.notConfiguredMessage
            NSApp.activate()
            alert.runModal()
            return
        }
        controller.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ on: Bool) {
        automaticChecks = on
        if on { start() }
        if started { controller.updater.automaticallyChecksForUpdates = on }
    }
}

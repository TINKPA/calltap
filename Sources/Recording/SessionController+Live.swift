import CallTapCore
import Detection
import Foundation
import Library

extension SessionController {
    /// The app's composition root: real settings, the library at
    /// `settings.libraryPath`, the bundled catalog (the user's own apps are
    /// merged from Settings), the live process monitor, and the
    /// post-processing queue with its state in
    /// `~/Library/Application Support/<bundle id>/queue.json`.
    ///
    /// The queue resumes whatever a previous run left in it. Call
    /// `startListening()` to begin detection. A new library folder chosen in
    /// Settings is used from the next launch.
    public static func live() -> SessionController {
        let settings = SettingsStore()
        let store = SessionStore(root: settings.value.libraryURL)
        let queue = PostProcessingQueue(store: store, stateFile: applicationSupportDirectory()
            .appendingPathComponent("queue.json"),
            options: { await MainActor.run { ProcessingOptions(settings.value) } })
        let catalog: AppCatalog
        var catalogError: String?
        do {
            catalog = try AppCatalog.bundled()
        } catch {
            Log.detection.error("bundled catalog unreadable: \(String(describing: error), privacy: .public)")
            catalogError = String(localized: "The built-in app list could not be read; only apps you added in Settings are detected.")
            catalog = .empty
        }
        let controller = SessionController(settings: settings, store: store, catalog: catalog,
                                           monitor: AudioProcessMonitor(), queue: queue)
        controller.lastError = catalogError
        Task { await queue.resume() }
        return controller
    }

    /// `~/Library/Application Support/<bundle id>/`; dev builds get their own folder.
    static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(Bundle.main.bundleIdentifier ?? CallTapIdentity.appBundleID,
                                           isDirectory: true)
    }
}

extension AppCatalog {
    /// A catalog with no apps, used when the bundled one cannot be read.
    static var empty: AppCatalog {
        // AppCatalog has no public memberwise init; decoding is its public constructor.
        try! JSONDecoder().decode(AppCatalog.self, from: Data(#"{"schema":1,"apps":[],"infra":[]}"#.utf8))
    }
}

import CallTapCore
import Detection
import Foundation
import Library
import Recording

/// The recording pipeline for one library folder and one app catalog.
///
/// `SessionStore` and `SessionController` fix their root and catalog at init,
/// so changing the library folder or the app list builds a new set (when no
/// call is being recorded) instead of mutating the running one.
@MainActor
final class AppServices {
    let store: SessionStore
    let queue: PostProcessingQueue
    let controller: SessionController
    /// What this set was built from; a different key means a rebuild is due.
    let key: Key

    struct Key: Equatable {
        var libraryPath: String
        var userApps: [AppCatalog.Entry]
        var deniedApps: Set<String>

        init(_ s: CallTapSettings) {
            libraryPath = s.libraryPath
            userApps = s.userApps
            deniedApps = s.deniedApps
        }
    }

    init(settings: SettingsStore) {
        let s = settings.value
        key = Key(s)
        store = SessionStore(root: URL(fileURLWithPath: (s.libraryPath as NSString).expandingTildeInPath,
                                       isDirectory: true))
        queue = PostProcessingQueue(store: store, stateFile: Self.supportDirectory.appendingPathComponent("queue.json"))
        let catalog = Self.bundledCatalog().merged(userApps: s.userApps, denied: s.deniedApps)
        controller = SessionController(settings: settings, store: store, catalog: catalog,
                                       monitor: AudioProcessMonitor(), queue: queue)
    }

    /// `~/Library/Application Support/<bundle id>/`, created on first use.
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? CallTapIdentity.appBundleID,
                                              isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// The shipped catalog, or an empty one if the resource is missing, so a
    /// broken bundle degrades to "no apps detected" instead of a crash.
    static func bundledCatalog() -> AppCatalog {
        if let catalog = try? AppCatalog.bundled() { return catalog }
        Log.detection.error("bundled app catalog missing; detection has no apps")
        return emptyCatalog
    }

    static let emptyCatalog: AppCatalog = {
        // AppCatalog has no public memberwise init; it is Codable data (§5.3).
        let json = Data(#"{"schema":1,"apps":[],"infra":[]}"#.utf8)
        return try! JSONDecoder().decode(AppCatalog.self, from: json)
    }()
}

extension AppCatalog.Entry {
    /// A user-added app (Settings › Apps › Add App…). The entry type has no
    /// public memberwise init, so it is built through its Codable form.
    static func userApp(bundleID: String, name: String) -> AppCatalog.Entry? {
        let json: [String: Any] = [
            "id": "user." + bundleID, "name": name, "kind": CallTarget.Kind.app.rawValue,
            "bundleIDs": [bundleID], "micAloneStarts": false, "tapRule": "bundle", "verified": false,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(AppCatalog.Entry.self, from: data)
    }
}

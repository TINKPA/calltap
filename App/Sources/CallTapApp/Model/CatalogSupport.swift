import CallTapCore
import Recording
import Detection
import Foundation

extension AppCatalog {
    /// The shipped catalog for Settings › Apps, or an empty one if the
    /// resource is missing, so a broken bundle shows "no apps" instead of crashing.
    static var bundledOrEmpty: AppCatalog {
        do {
            return try AppCatalog.bundled()
        } catch {
            Log.detection.error("bundled app catalog unreadable: \(String(describing: error), privacy: .public)")
            return AppCatalog(apps: [], infra: [])
        }
    }
}

extension AppCatalog.Entry {
    /// A user-added app (Settings › Apps › Add App…): records when it plays
    /// sound and uses the microphone, like the chat apps.
    static func userApp(bundleID: String, name: String) -> AppCatalog.Entry {
        AppCatalog.Entry(id: "user." + bundleID, name: name, kind: .app, bundleIDs: [bundleID],
                         micAloneStarts: false)
    }
}

/// Settings › Apps edits, kept out of the view so they can be tested.
enum UserApps {
    /// "Add App…": an app the catalog already knows is switched back on
    /// instead of added twice (two entries for one bundle would detect one
    /// call as two apps, and the copy would undo the user's "off").
    static func add(bundleID: String, name: String, to settings: inout CallTapSettings, catalog: [AppCatalog.Entry]) {
        if let known = catalog.first(where: { owns($0, bundleID) }) {
            settings.deniedApps.remove(known.id)
            return
        }
        if let added = settings.userApps.first(where: { owns($0, bundleID) }) {
            settings.deniedApps.remove(added.id)
            return
        }
        settings.userApps.append(.userApp(bundleID: bundleID, name: name))
    }

    /// "Remove": also forgets a "Never" entry for it, which would otherwise
    /// linger in the list under its raw id.
    static func remove(_ id: String, from settings: inout CallTapSettings) {
        settings.userApps.removeAll { $0.id == id }
        settings.deniedApps.remove(id)
    }

    private static func owns(_ entry: AppCatalog.Entry, _ bundleID: String) -> Bool {
        entry.bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }
}

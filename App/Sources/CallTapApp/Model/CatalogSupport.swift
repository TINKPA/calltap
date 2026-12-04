import CallTapCore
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

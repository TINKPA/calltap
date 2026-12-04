import CallTapCore
import Detection
import Foundation
import Library

/// Names the app behind a prototype folder's `<query>` from the catalog, for
/// `LegacyImporter` (which cannot import Detection itself).
public enum LegacyApps {
    /// The catalog app a query names: a bundle ID (or a dotted child of one),
    /// or a catalog id or display name. Nil leaves it to the importer's own
    /// table (process names such as `avconferenced`).
    public static func identity(for query: String, in catalog: AppCatalog) -> LegacyImporter.AppIdentity? {
        let byName = catalog.apps.first {
            $0.id.caseInsensitiveCompare(query) == .orderedSame || $0.name.caseInsensitiveCompare(query) == .orderedSame
        }
        guard let entry = catalog.entry(forBundleID: query) ?? byName else { return nil }
        let bundleID = query.contains(".") ? query : entry.bundleIDs.first ?? ""
        return LegacyImporter.AppIdentity(name: entry.name, bundleID: bundleID)
    }
}

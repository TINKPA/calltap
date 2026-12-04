import Detection
import Foundation
import Library
import Recording

/// `calltap import <folder> [--dry-run]`: turns prototype recordings in
/// `folder` into library sessions in place (§12). Never moves audio; with
/// `--dry-run`, only reports what it would do.
func importLegacy(folder: String, dryRun: Bool) async throws {
    let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        throw CLIError("not a folder: \(url.path)")
    }
    let catalog = try AppCatalog.bundled()
    let report = try await LegacyImporter.importFolders(in: url, resolveApp: { LegacyApps.identity(for: $0, in: catalog) },
                                                        dryRun: dryRun)
    let verb = dryRun ? "would import" : "imported"
    for name in report.importedFolders { print("\(verb)  \(name)") }
    for name in report.skipped.sorted() { print("skipped   \(name)") }
    print("\(report.imported) \(dryRun ? "to import" : "imported"), \(report.alreadyImported) already imported, "
          + "\(report.skipped.count) skipped" + (dryRun ? " (dry run: nothing written)" : ""))
}

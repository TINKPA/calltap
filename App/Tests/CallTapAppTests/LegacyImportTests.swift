import Foundation
import Recording
import Testing
@testable import CallTapApp

@MainActor @Suite struct LegacyImportTests {
    /// A throwaway folder; the system clears the temporary directory.
    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("calltap-legacy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func folder(_ root: URL, _ name: String, files: [String]) throws {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for file in files { try Data([0]).write(to: dir.appendingPathComponent(file)) }
    }

    @Test func previewCountsOnlyPrototypeRecordings() throws {
        let root = try scratch()
        try folder(root, "us.zoom.xos-2026-11-01T21-53-34Z", files: ["remote.m4a", "mic.m4a"])
        try folder(root, "avconferenced-2026-11-02T08-00-00Z", files: ["mic.caf"])
        try folder(root, "com.apple.FaceTime-2026-11-03T08-00-00Z", files: ["remote.caf", "session.json"])
        try folder(root, "Holiday photos", files: ["remote.m4a"])
        try folder(root, "xinWeChat-2026-11-04T08-00-00Z", files: ["notes.txt"])
        let preview = try LegacyImportPreview.scan(root)
        #expect(preview == LegacyImportPreview(importable: 2, alreadyImported: 1))
        #expect(!preview.isEmpty)
    }

    @Test func previewOfMissingFolderThrows() {
        #expect(throws: (any Error).self) {
            try LegacyImportPreview.scan(URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        }
    }

    func state(_ phase: LegacyImportPhase, other: Bool = true, use: Bool = true) -> LegacyImportState {
        LegacyImportState(folder: URL(fileURLWithPath: "/tmp/rec"), phase: phase, isOtherFolder: other,
                          useAsLibrary: use)
    }

    @Test func sheetText() {
        #expect(LegacyImportSheet.headline(state(.preview(.init(importable: 3, alreadyImported: 0))))
            == "3 recordings to import")
        #expect(LegacyImportSheet.headline(state(.preview(.init(importable: 1, alreadyImported: 0))))
            == "1 recording to import")
        #expect(LegacyImportSheet.headline(state(.preview(.init(importable: 0, alreadyImported: 4))))
            == "No new prototype recordings in this folder")
        #expect(LegacyImportSheet.details(state(.preview(.init(importable: 0, alreadyImported: 4))))
            .first == "4 already imported.")
        let done = LegacyImportResult(imported: 5, alreadyImported: 0, skipped: 2)
        #expect(LegacyImportSheet.headline(state(.finished(done))) == "Imported 5 recordings")
        #expect(LegacyImportSheet.details(state(.finished(done))).contains { $0.hasPrefix("2 skipped") })
    }

    @Test func switchesOnlyWhenTheLibraryFolderChanges() {
        let done = LegacyImportResult(imported: 5, alreadyImported: 0, skipped: 0)
        #expect(LegacyImportSheet.switchedLibrary(state(.finished(done))))
        #expect(!LegacyImportSheet.switchedLibrary(state(.finished(done), other: false)))
        #expect(!LegacyImportSheet.switchedLibrary(state(.finished(done), use: false)))
        #expect(!LegacyImportSheet.switchedLibrary(state(.finished(.init(imported: 0, alreadyImported: 0, skipped: 1)))))
        #expect(!LegacyImportSheet.switchedLibrary(state(.preview(.init(importable: 1, alreadyImported: 0)))))
    }

    /// The library follows the folder at once; no restart is offered any more.
    @Test func switchedFolderSaysWhenItApplies() {
        let done = LegacyImportResult(imported: 5, alreadyImported: 0, skipped: 0)
        var s = state(.finished(done))
        #expect(LegacyImportSheet.details(s).last == "The Library now shows this folder.")
        s.callInProgress = true
        #expect(LegacyImportSheet.details(s).last
            == "CallTap switches to this folder when the call being recorded ends.")
    }

    @Test func pendingSwitchComparesStandardizedPaths() {
        let a = URL(fileURLWithPath: "/tmp/lib")
        #expect(!AppModel.isPendingSwitch(settings: URL(fileURLWithPath: "/tmp/./lib"), active: a))
        #expect(AppModel.isPendingSwitch(settings: URL(fileURLWithPath: "/tmp/other"), active: a))
    }

    @Test func diagnosticsSettingsHideTheHomeFolder() {
        var s = CallTapSettings()
        s.libraryPath = NSHomeDirectory() + "/Documents/CallTap"
        s.hookPath = NSHomeDirectory() + "/bin/hook.sh"
        let r = Troubleshooting.redacted(s)
        #expect(r.libraryPath == "~/Documents/CallTap")
        #expect(r.hookPath == "~/bin/hook.sh")
    }

    @Test func downloadLabel() {
        #expect(DownloadProgressBar.label(nil) == "Preparing…")
        #expect(DownloadProgressBar.label(0.426).hasPrefix("43"))
        #expect(DownloadProgressBar.label(1.5).hasPrefix("100"))
    }
}

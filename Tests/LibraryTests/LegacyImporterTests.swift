import CallTapCore
import Foundation
@testable import Library
import Testing

@Suite struct LegacyImporterTests {
    /// A synthetic prototype library with every shape seen in real ones.
    private func legacyRoot(_ box: Sandbox) throws -> URL {
        let root = box.root
        let fm = FileManager.default
        func folder(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        // Compressed call with a dashboard leftover.
        let zoom = try folder("us.zoom.xos-2026-11-01T21-53-34Z")
        try AudioFixture.write(zoom.appendingPathComponent("remote.m4a"), seconds: 2, channels: 2)
        try AudioFixture.write(zoom.appendingPathComponent("mic.m4a"), seconds: 2, channels: 1)
        try AudioFixture.write(zoom.appendingPathComponent(".dash_remote_fs.m4a"), seconds: 1, channels: 2)
        // Remote got no audio (header-only CAF), mic compressed; plus a transcript.
        let call = try folder("com.apple.avconferenced-2026-11-02T23-02-11Z")
        try AudioFixture.writeHeaderOnly(call.appendingPathComponent("remote.caf"))
        try AudioFixture.write(call.appendingPathComponent("mic.m4a"), seconds: 1.5, channels: 1)
        try Data("# notes\n".utf8).write(to: call.appendingPathComponent("transcript.md"))
        // Uncompressed CAFs, bare process-name query.
        let wechat = try folder("xinWeChat-2026-10-30T19-51-33Z")
        try AudioFixture.write(wechat.appendingPathComponent("remote.caf"), seconds: 1, channels: 2)
        try AudioFixture.write(wechat.appendingPathComponent("mic.caf"), seconds: 1, channels: 1)
        // Not recordings.
        _ = try folder("notes")
        _ = try folder("us.zoom.xos-2026-11-05T10-00-00Z")   // right name, no audio
        for url in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for file in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                try AudioFixture.setModified(file, oneHourAgo)
            }
        }
        return root
    }

    /// name → (size, mtime) of every file, recursively.
    private func snapshot(_ root: URL) throws -> [String: [String]] {
        var result: [String: [String]] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        while let url = e?.nextObject() as? URL {
            let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey])
            if v.isDirectory == true { continue }
            result[url.path] = ["\(v.fileSize ?? -1)", "\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)"]
        }
        return result
    }

    @Test func importsInPlaceWithoutTouchingAudio() async throws {
        let box = try Sandbox()
        let root = try legacyRoot(box)
        let before = try snapshot(root)
        let report = try await LegacyImporter.importFolders(in: root)

        #expect(report.imported == 3)
        #expect(report.skipped.sorted() == ["notes", "us.zoom.xos-2026-11-05T10-00-00Z"])
        #expect(report.alreadyImported == 0)

        let after = try snapshot(root)
        for (path, meta) in before { #expect(after[path] == meta, "\(path) changed") }
        let added = Set(after.keys).subtracting(before.keys)
        #expect(added.count == 3 && added.allSatisfy { $0.hasSuffix("/" + SessionStore.manifestName) })
        #expect(box.trashed().isEmpty)
    }

    @Test func dryRunReportsWithoutWriting() async throws {
        let box = try Sandbox()
        let root = try legacyRoot(box)
        let before = try snapshot(root)
        let report = try await LegacyImporter.importFolders(in: root, resolveApp: { _ in nil }, dryRun: true)
        #expect(report.imported == 3)
        #expect(report.importedFolders == ["com.apple.avconferenced-2026-11-02T23-02-11Z",
                                           "us.zoom.xos-2026-11-01T21-53-34Z", "xinWeChat-2026-10-30T19-51-33Z"])
        #expect(try snapshot(root) == before, "a dry run writes nothing")
        let real = try await LegacyImporter.importFolders(in: root)
        #expect(real.importedFolders == report.importedFolders)
    }

    @Test func manifestsDescribeTheLegacyFolders() async throws {
        let box = try Sandbox()
        let root = try legacyRoot(box)
        _ = try await LegacyImporter.importFolders(in: root)
        let sessions = try await box.store().all()
        #expect(sessions.map(\.app) == ["FaceTime", "Zoom", "WeChat"], "newest first")

        let zoom = try #require(sessions.first { $0.app == "Zoom" })
        #expect(zoom.bundleID == "us.zoom.xos")
        #expect(zoom.startedAt == ISO8601DateFormatter().date(from: "2026-11-01T21:53:34Z"))
        #expect(zoom.tracks.map(\.file) == ["remote.m4a", "mic.m4a"])
        #expect(zoom.tracks.allSatisfy { $0.codec == .aac && abs($0.duration - 2) < 0.05 })
        #expect(zoom.tracks.allSatisfy { $0.peakDB > -20 && $0.peakDB < 0 }, "levels measured")
        #expect(zoom.endedAt.map { $0.timeIntervalSince(zoom.startedAt) } ?? 0 > 1.9)
        #expect(zoom.detection.trigger == LegacyImporter.trigger)
        #expect(zoom.transcript == .pending)

        let call = try #require(sessions.first { $0.bundleID == "com.apple.avconferenced" })
        #expect(call.tracks.first { $0.name == .remote }?.codec == .caf)
        #expect(call.detection.healthFlags == ["emptyTrack.remote"])
        #expect(call.transcript == .done(file: "transcript.md", engine: LegacyImporter.trigger, locale: nil))

        let wechat = try #require(sessions.first { $0.app == "WeChat" })
        #expect(wechat.bundleID == "com.tencent.xinWeChat")
        #expect(wechat.tracks.allSatisfy { $0.codec == .caf })
    }

    @Test func isIdempotent() async throws {
        let box = try Sandbox()
        let root = try legacyRoot(box)
        _ = try await LegacyImporter.importFolders(in: root)
        let first = try await box.store().all()
        let again = try await LegacyImporter.importFolders(in: root)
        #expect(again.imported == 0)
        #expect(again.alreadyImported == 3)
        #expect(try await box.store().all() == first)

        // A lost manifest comes back with the same id.
        let folder = root.appendingPathComponent("us.zoom.xos-2026-11-01T21-53-34Z")
        let oldID = try SessionStore.readManifest(at: folder.appendingPathComponent(SessionStore.manifestName)).id
        try box.trasher.trash(folder.appendingPathComponent(SessionStore.manifestName))
        #expect(try await LegacyImporter.importFolders(in: root).imported == 1)
        #expect(try SessionStore.readManifest(at: folder.appendingPathComponent(SessionStore.manifestName)).id == oldID)
    }

    @Test func leavesFoldersThatAreStillRecording() async throws {
        let box = try Sandbox()
        let folder = box.root.appendingPathComponent("us.zoom.xos-2026-12-01T21-58-34Z")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try AudioFixture.write(folder.appendingPathComponent("remote.caf"), seconds: 1, channels: 2)
        let report = try await LegacyImporter.importFolders(in: box.root)
        #expect(report.imported == 0)
        #expect(report.skipped == [folder.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(SessionStore.manifestName).path))
    }

    @Test func callerCanResolveAppNames() async throws {
        let box = try Sandbox()
        let root = try legacyRoot(box)
        _ = try await LegacyImporter.importFolders(in: root, resolveApp: { query in
            query == "us.zoom.xos" ? .init(name: "Zoom Workplace", bundleID: "us.zoom.xos") : nil
        })
        let apps = try await box.store().all().map(\.app)
        #expect(apps.contains("Zoom Workplace"))
        #expect(apps.contains("WeChat"), "unresolved queries fall back to the built-in table")
    }

    @Test func folderNameParsing() throws {
        let parsed = try #require(LegacyImporter.parseFolderName("com.apple.FaceTime-2026-11-09T23-36-57Z"))
        #expect(parsed.query == "com.apple.FaceTime")
        #expect(parsed.startedAt == ISO8601DateFormatter().date(from: "2026-11-09T23:36:57Z"))
        #expect(LegacyImporter.parseFolderName("2026-11-09T23-36-57Z") == nil)
        #expect(LegacyImporter.parseFolderName("-2026-11-09T23-36-57Z") == nil)
        #expect(LegacyImporter.parseFolderName("zoom-2026-13-09T23-36-57Z") == nil)
        #expect(LegacyImporter.parseFolderName("2026-12-01 1000 Zoom") == nil)
    }

    @Test func builtInIdentities() {
        #expect(LegacyImporter.builtInIdentity(for: "avconferenced").bundleID == "com.apple.avconferenced")
        #expect(LegacyImporter.builtInIdentity(for: "com.example.Caller") == .init(name: "Caller", bundleID: "com.example.Caller"))
        #expect(LegacyImporter.builtInIdentity(for: "Signal") == .init(name: "Signal", bundleID: ""))
    }

    @Test func stableIDsAreDeterministicAndVersion5() {
        let a = LegacyImporter.stableID(forFolderNamed: "x-2026-11-01T21-53-34Z")
        #expect(a == LegacyImporter.stableID(forFolderNamed: "x-2026-11-01T21-53-34Z"))
        #expect(a != LegacyImporter.stableID(forFolderNamed: "x-2026-11-01T21-53-35Z"))
        #expect(a.uuidString.dropFirst(14).first == "5")
    }
}

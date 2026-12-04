import CallTapCore
import Foundation
@testable import Library
import Testing

@Suite struct SessionStoreTests {
    @Test func createListUpdate() async throws {
        let box = try Sandbox()
        let store = box.store()
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let a = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection, startedAt: start)
        let b = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection, startedAt: start)
        #expect(a.url != b.url, "same minute must not collide")
        try await store.update(a.id) { $0.userTitle = "Weekly sync" }
        let all = try await store.all()
        #expect(all.count == 2)
        #expect(all.first { $0.id == a.id }?.userTitle == "Weekly sync")
    }

    @Test func manifestRoundTripsEveryField() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection,
                                            startedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let ended = Date(timeIntervalSince1970: 1_780_003_600)
        try await store.update(folder.id) { m in
            m.endedAt = ended
            m.tracks = [TrackEntry(name: .remote, file: "remote.caf", duration: 3600, peakDB: -12.5),
                        TrackEntry(name: .mic, file: "mic.caf", duration: 3600, peakDB: -20, inputDevice: "Built-in",
                                   filledSilenceSeconds: 1.5, rebuilds: 2)]
            m.detection.stopReason = "callEnded"
            m.detection.healthFlags = ["suspectNoPermission"]
            m.detection.echoSegmentsDropped = 3
            m.transcript = .done(file: "transcript.md", engine: "SpeechTranscriber", locale: "en-US")
            m.summary = .failed(message: "context too long")
            m.hook = HookStatus(exitCode: 0, stderrTail: "", duration: 1.2, timedOut: false, ranAt: ended)
            m.userTitle = "Planning"
            m.tags = ["work"]
        }
        let stored = try await store.manifest(for: folder.id)
        let fresh = try await SessionStore(root: box.root, trasher: box.trasher).manifest(for: folder.id)
        #expect(stored == fresh)
        #expect(fresh.tracks.count == 2)
        #expect(fresh.tracks[1].inputDevice == "Built-in")
        #expect(fresh.summary == .failed(message: "context too long"))
        #expect(fresh.schema == SessionManifest.currentSchema)
    }

    @Test func folderNameCollisionsGetSuffixes() async throws {
        let box = try Sandbox()
        let store = box.store()
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let base = "\(SessionStore.folderDate(start)) Zoom"
        // Someone else already made the first name (e.g. a second app instance).
        try FileManager.default.createDirectory(at: box.root.appendingPathComponent(base),
                                                withIntermediateDirectories: false)
        var names: [String] = []
        for _ in 0..<3 {
            names.append(try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection,
                                                startedAt: start).url.lastPathComponent)
        }
        #expect(names == ["\(base) 2", "\(base) 3", "\(base) 4"])
    }

    @Test func folderNamesAreSafe() {
        #expect(SessionStore.safeName("Feishu / Lark") == "Feishu - Lark")
        #expect(SessionStore.safeName("  ") == "Call")
        #expect(SessionStore.safeName("..hidden") == "hidden")
        #expect(SessionStore.safeName("a:b") == "a-b")
    }

    @Test func concurrentUpdatesFromTwoStoresLoseNothing() async throws {
        let box = try Sandbox()
        let first = box.store()
        let second = box.store()
        let id = try await first.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection).id
        _ = try await second.all()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                let store = i.isMultiple(of: 2) ? first : second
                group.addTask { try await store.addTag("t\(i)", to: id) }
            }
            try await group.waitForAll()
        }
        let tags = try await first.manifest(for: id).tags
        #expect(Set(tags) == Set((0..<40).map { "t\($0)" }))
    }

    @Test func titleAndTagsAreNormalised() async throws {
        let box = try Sandbox()
        let store = box.store()
        let id = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection).id
        try await store.setTitle("  Budget review \n", for: id)
        #expect(try await store.manifest(for: id).userTitle == "Budget review")
        try await store.setTitle("   ", for: id)
        #expect(try await store.manifest(for: id).userTitle == nil)

        try await store.setTags([" Work", "work", "", "Clients "], for: id)
        #expect(try await store.manifest(for: id).tags == ["Work", "Clients"])
        try await store.addTag("WORK", to: id)
        try await store.addTag("Q4", to: id)
        try await store.removeTag("clients", from: id)
        #expect(try await store.manifest(for: id).tags == ["Work", "Q4"])
    }

    @Test func trashMovesTheFolderAndNeverDeletes() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        try Data("audio".utf8).write(to: folder.url.appendingPathComponent("remote.caf"))
        try await store.trash(folder.id)

        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        #expect(box.trashed() == [folder.url.lastPathComponent])
        let moved = box.trashDir.appendingPathComponent(folder.url.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("remote.caf").path))
        #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent(SessionStore.manifestName).path))
        #expect(try await store.all().isEmpty)
        await #expect(throws: CocoaError.self) { try await store.folder(for: folder.id) }
    }

    @Test func trashFileRefusesEscapesAndKeepsTheManifest() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        try Data("old".utf8).write(to: folder.url.appendingPathComponent("transcript.md"))
        try await store.trashFile(named: "transcript.md", in: folder.id)
        #expect(box.trashed() == ["transcript.md"])
        try await store.trashFile(named: "transcript.md", in: folder.id)   // already gone: no-op
        for bad in ["../x", SessionStore.manifestName, "", ".."] {
            await #expect(throws: CocoaError.self) { try await store.trashFile(named: bad, in: folder.id) }
        }
    }

    @Test func audioFilesFollowManifestThenFallBack() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        // Recording in progress: no tracks in the manifest yet, CAFs on disk.
        try Data().write(to: folder.url.appendingPathComponent("remote.caf"))
        try Data().write(to: folder.url.appendingPathComponent("mic.caf"))
        var files = try await store.audioFiles(for: folder.id)
        #expect(files[.remote]?.lastPathComponent == "remote.caf")
        #expect(files[.mic]?.lastPathComponent == "mic.caf")

        // Manifest names a CAF that was already replaced by an m4a.
        try await store.update(folder.id) { $0.tracks = [TrackEntry(name: .remote, file: "remote.caf")] }
        try FileManager.default.moveItem(at: folder.url.appendingPathComponent("remote.caf"),
                                         to: folder.url.appendingPathComponent("remote.m4a"))
        files = try await store.audioFiles(for: folder.id)
        #expect(files[.remote]?.lastPathComponent == "remote.m4a")
    }

    @Test func duplicateIDsKeepTheFirstFolder() async throws {
        let box = try Sandbox()
        let store = box.store()
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        let copy = box.root.appendingPathComponent(folder.url.lastPathComponent + " copy")
        try FileManager.default.copyItem(at: folder.url, to: copy)
        #expect(try await store.all().count == 1)
        #expect(try await store.folder(for: folder.id).url.lastPathComponent == folder.url.lastPathComponent)
    }

    @Test func unreadableManifestsAreSkipped() async throws {
        let box = try Sandbox()
        let store = box.store()
        let broken = box.root.appendingPathComponent("broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: broken.appendingPathComponent(SessionStore.manifestName))
        _ = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        #expect(try await store.all().count == 1)
    }

    @Test func symlinkedRootWorks() async throws {
        let box = try Sandbox()
        let link = box.base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: box.root)
        _ = try await box.store().create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        let viaLink = SessionStore(root: link, trasher: box.trasher)
        #expect(try await viaLink.all().count == 1)
        #expect(try await LegacyImporter.importFolders(in: link).alreadyImported == 1)
    }

    @Test func missingRootListsNothing() async throws {
        let box = try Sandbox()
        let store = SessionStore(root: box.base.appendingPathComponent("nope"), trasher: box.trasher)
        #expect(try await store.all().isEmpty)
    }

    @Test func ownChangesAreBroadcast() async throws {
        let box = try Sandbox()
        let store = box.store()
        let stream = store.changes
        let folder = try await store.create(app: "Zoom", bundleID: "us.zoom.xos", detection: zoomDetection)
        try await store.setTitle("x", for: folder.id)
        try await store.trash(folder.id)
        var seen: [SessionStore.Change] = []
        for await change in stream where change != .external {
            seen.append(change)
            if seen.count == 3 { break }
        }
        #expect(seen == [.created(folder.id), .updated(folder.id), .trashed(folder.id)])
    }

    @Test func externalChangesAreNoticed() async throws {
        let box = try Sandbox()
        let store = box.store()
        let stream = store.changes
        try await Task.sleep(for: .milliseconds(300))   // FSEvents needs a moment to arm
        // Another process drops in a session folder.
        let foreign = box.root.appendingPathComponent("from elsewhere")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        let manifest = SessionManifest(app: "Zoom", bundleID: "us.zoom.xos", startedAt: Date(), detection: zoomDetection)
        try SessionStore.writeManifest(manifest, to: foreign.appendingPathComponent(SessionStore.manifestName))
        let change = await firstChange(in: stream, within: .seconds(10)) { $0 == .external }
        #expect(change == .external)
    }

    @Test func watcherIgnoresAudioWritesAndHiddenFiles() {
        #expect(FolderWatcher.isRelevant(relativePath: "2026-12-01 1000 Zoom", rootChanged: false))
        #expect(FolderWatcher.isRelevant(relativePath: "2026-12-01 1000 Zoom/session.json", rootChanged: false))
        #expect(!FolderWatcher.isRelevant(relativePath: "2026-12-01 1000 Zoom/remote.caf", rootChanged: false))
        #expect(!FolderWatcher.isRelevant(relativePath: ".DS_Store", rootChanged: false))
        #expect(!FolderWatcher.isRelevant(relativePath: "a/b/session.json", rootChanged: false))
        #expect(!FolderWatcher.isRelevant(relativePath: "", rootChanged: false))
        #expect(FolderWatcher.isRelevant(relativePath: "", rootChanged: true))
        #expect(FolderWatcher.relative("/x/lib/a/", to: "/x/lib") == "a")
        #expect(FolderWatcher.relative("/x/library", to: "/x/lib") == nil)
    }

    @Test func intoTrasherNeverOverwrites() throws {
        let box = try Sandbox()
        for _ in 0..<2 {
            let file = box.base.appendingPathComponent("remote.caf")
            try Data("x".utf8).write(to: file)
            try box.trasher.trash(file)
        }
        #expect(box.trashed() == ["remote 2.caf", "remote.caf"])
    }
}

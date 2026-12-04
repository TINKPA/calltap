import CallTapCore
import Detection
import Foundation
import Library
import Recording
import Testing
@testable import CallTapApp

/// Regression tests for the app review fixes.
@MainActor @Suite struct ReviewFixTests {
    func manifest() -> SessionManifest {
        SessionManifest(app: "Zoom", bundleID: "us.zoom.xos", startedAt: Date(timeIntervalSince1970: 0),
                        detection: DetectionInfo(mode: .ask, trigger: "t"))
    }

    func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("calltap-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Warnings say what happened, in words

    @Test func knownHealthFlagsAreDescribedNotShownRaw() {
        for flag in ["micUnavailable", "interrupted", "emptyTrack.remote", "emptyTrack.mic",
                     "compressionFailed.remote", "suspectNoPermission"] {
            let message = SessionPresentation.flagMessage(flag)
            #expect(!message.contains(flag), "\(flag) → \(message)")
            #expect(!message.hasPrefix("Recording problem"))
        }
        #expect(SessionPresentation.flagMessage("somethingNew") == "Recording problem: somethingNew")
    }

    @Test func refusedCompressionIsAWarning() {
        var m = manifest()
        var remote = TrackEntry(name: .remote, file: "remote.caf", duration: 60, peakDB: -10)
        remote.compressionError = "disk full"
        m.tracks = [remote, TrackEntry(name: .mic, file: "mic.m4a", duration: 60, peakDB: -10, codec: .aac)]
        let messages = SessionPresentation.warnings(m).map(\.message)
        #expect(messages == ["The other side's track was not compressed: disk full"])
    }

    @Test func inputDeviceComesFromTheMicTrack() {
        var m = manifest()
        #expect(SessionPresentation.inputDevice(m) == nil)
        m.tracks = [TrackEntry(name: .remote, file: "remote.caf", inputDevice: "Wrong"),
                    TrackEntry(name: .mic, file: "mic.caf", inputDevice: " MacBook Pro Microphone ")]
        #expect(SessionPresentation.inputDevice(m) == "MacBook Pro Microphone")
        m.tracks[1].inputDevice = "  "
        #expect(SessionPresentation.inputDevice(m) == nil)
    }

    // MARK: Rename

    @Test func savingTheAutomaticTitleUnchangedDoesNotPinIt() {
        var m = manifest()
        #expect(!SessionPresentation.renameChangesTitle(m, to: "Zoom call ", current: "Zoom call"))
        #expect(!SessionPresentation.renameChangesTitle(m, to: "", current: "Zoom call"))
        #expect(SessionPresentation.renameChangesTitle(m, to: "Budget", current: "Zoom call"))
        m.userTitle = "Budget"
        #expect(SessionPresentation.renameChangesTitle(m, to: "", current: "Budget"))
        #expect(SessionPresentation.renameChangesTitle(m, to: "Other", current: "Budget"))
    }

    // MARK: Settings › Apps

    @Test func addingACatalogAppTurnsItBackOnInsteadOfDuplicatingIt() {
        let zoom = AppCatalog.Entry(id: "zoom", name: "Zoom", kind: .meeting, bundleIDs: ["us.zoom.xos"],
                                    micAloneStarts: true)
        var s = CallTapSettings()
        s.deniedApps = ["zoom"]
        UserApps.add(bundleID: "us.zoom.xos", name: "zoom.us", to: &s, catalog: [zoom])
        #expect(s.userApps.isEmpty)
        #expect(s.deniedApps.isEmpty)

        UserApps.add(bundleID: "com.example.Phone", name: "Phone", to: &s, catalog: [zoom])
        UserApps.add(bundleID: "com.example.Phone", name: "Phone", to: &s, catalog: [zoom])
        #expect(s.userApps.map(\.id) == ["user.com.example.Phone"])
    }

    @Test func removingAUserAppForgetsItsNeverEntry() {
        var s = CallTapSettings()
        UserApps.add(bundleID: "com.example.Phone", name: "Phone", to: &s, catalog: [])
        s.deniedApps.insert("user.com.example.Phone")
        UserApps.remove("user.com.example.Phone", from: &s)
        #expect(s.userApps.isEmpty)
        #expect(s.deniedApps.isEmpty)
    }

    // MARK: Menu

    @Test func detectionSwitchIsNotDerivedFromARecordingState() {
        let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                                pid: 1, objectIDs: [])
        var state = MenuBarState(status: .recording(target, startedAt: Date()))
        #expect(state.isDetecting)
        state.detectionOn = false
        #expect(!state.isDetecting)
        #expect(!MenuBarState(status: .paused).isDetecting)
    }

    // MARK: Library follows the folder

    @Test func rebindingShowsTheNewLibraryOnly() async throws {
        let rootA = try scratch(), rootB = try scratch()
        let storeA = SessionStore(root: rootA), storeB = SessionStore(root: rootB)
        _ = try await storeA.create(app: "Zoom", bundleID: "us.zoom.xos",
                                    detection: DetectionInfo(mode: .ask, trigger: "t"))
        let queue = PostProcessingQueue(store: storeA, stateFile: rootA.appendingPathComponent("queue.json"))
        let library = LibraryModel()
        library.bind(store: storeA, queue: queue)
        await library.reload()
        #expect(library.manifests.count == 1)
        library.bind(store: storeB, queue: queue)
        #expect(library.manifests.isEmpty)
        await library.reload()
        #expect(library.manifests.isEmpty)
        #expect(library.hasLoaded)
    }
}

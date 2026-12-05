import AudioCapture
import CallTapCore
import Detection
import Foundation
import Library
@testable import Recording
import Testing

@MainActor @Test func controllerStartsIdle() throws {
    let root = scratchDirectory()
    let store = SessionStore(root: root)
    let defaults = UserDefaults(suiteName: "calltap-tests-\(UUID().uuidString)")!
    let controller = SessionController(settings: SettingsStore(defaults: defaults), store: store,
                                       catalog: try AppCatalog.bundled(), monitor: AudioProcessMonitor(),
                                       queue: PostProcessingQueue(store: store, stateFile: root.appendingPathComponent("queue.json")))
    #expect(controller.state == .idle)
    #expect(controller.settings.value.startMode == .ask)
    #expect(SessionController.askTimeout == 5)
}

/// A controller wired to fakes: scripted detector actions, fake tracks, a
/// manual clock, and a queue whose engines finish instantly.
@MainActor
final class Harness {
    let clock = ManualClock(1000)
    let root = scratchDirectory()
    let source = FakeSource()
    let recorders = FakeRecorders()
    let script = DetectorScript()
    let settings = SettingsStore(defaults: UserDefaults(suiteName: "calltap-tests-\(UUID().uuidString)")!)
    let store: SessionStore
    let queue: PostProcessingQueue
    let controller: SessionController
    private let host = Locked<UInt64>(1_000_000)

    static let zoom = CallTarget(catalogID: "zoom", appName: "Calltap Test Call", bundleID: "us.zoom.xos",
                                 kind: .meeting, pid: 500, objectIDs: [42])
    static let zoomInCall = AudioProcessInfo(objectID: 42, pid: 500, parentPID: 1, bundleID: "us.zoom.xos",
                                             name: "zoom.us", isUsingMic: true, isOutputting: true)

    init(mode: SessionController.Mode = .ask) async throws {
        store = SessionStore(root: root.appendingPathComponent("Library"))
        queue = PostProcessingQueue(
            store: store, stateFile: root.appendingPathComponent("queue.json"),
            options: { ProcessingOptions(locale: Locale(identifier: "en-US"), summaryEnabled: false) },
            engines: ProcessingEngines(compress: { _, _, _ in Compressor.SessionResult() }, transcriber: { _ in nil },
                                       summarizer: FakeSummarizer(log: WorkLog(), title: Locked("")),
                                       summarizerID: "fake", runHook: { _, _, _ in throw FakeError("no hook") }))
        settings.value.startMode = mode
        let host = self.host
        controller = SessionController(settings: settings, store: store, catalog: try AppCatalog.bundled(),
                                       source: source, recorders: recorders, queue: queue, clock: clock,
                                       hostTime: { host.value }, makeDetector: script.factory,
                                       levelInterval: .seconds(3600))
        controller.startListening()
        await controller.settle()
    }

    /// Advances time by `dt` and feeds one snapshot; the detector answers with `actions`.
    func tick(_ dt: TimeInterval = 1, _ actions: [DetectorAction] = [],
              processes: [AudioProcessInfo] = [zoomInCall]) async {
        clock.advance(by: dt)
        host.mutate { $0 += UInt64(dt * 1_000_000_000) }
        script.next.value = actions
        let snapshot = AudioSnapshot(time: clock.now, processes: processes)
        source.current.value = snapshot
        await controller.handle(snapshot)
    }

    func start(_ trigger: String = "output+mic") async {
        await tick(1, [.startRecording(target: Self.zoom, trigger: trigger)])
    }

    var session: SessionController.Session? {
        switch controller.state {
        case .pending(let s), .recording(let s): s
        default: nil
        }
    }

    func manifests() async throws -> [SessionManifest] {
        try await store.all()
    }
}

@MainActor @Suite struct SessionControllerFlows {
    @Test func askModeRecordsAtOnceAndKeepsWhenUnanswered() async throws {
        let h = try await Harness(mode: .ask)
        #expect(h.controller.state == .listening)
        await h.start()
        guard case .pending(let session) = h.controller.state else {
            Issue.record("expected pending, got \(h.controller.state)"); return
        }
        #expect(h.recorders.remotes.value.count == 1)
        #expect(h.recorders.mics.value.count == 1)
        #expect(h.recorders.remotes.value[0].t0 == h.recorders.mics.value[0].t0)
        #expect(h.recorders.remotes.value[0].url.lastPathComponent == "remote.caf")
        #expect(h.recorders.remotes.value[0].targets?.bundleIDs == ["us.zoom.xos", "us.zoom.caphost"])
        #expect(await h.queue.isPaused)

        await h.tick(3)
        #expect(h.controller.state == .pending(session))
        await h.tick(2)
        #expect(h.controller.state == .recording(session))
    }

    @Test func keepEndsTheQuestionEarly() async throws {
        let h = try await Harness(mode: .ask)
        await h.start()
        let session = try #require(h.session)
        h.controller.keep()
        #expect(h.controller.state == .recording(session))
    }

    @Test func callEndStopsBothTracksTogetherAndEnqueues() async throws {
        let h = try await Harness(mode: .auto)
        await h.start("micAloneStarts")
        let session = try #require(h.session)
        #expect(h.controller.state == .recording(session))
        await h.tick(60)
        await h.tick(1, [.stopRecording(reason: .callEnded)], processes: [])

        #expect(h.controller.state == .listening)
        let remoteStop = try #require(h.recorders.remotes.value[0].stoppedAt.value)
        #expect(h.recorders.mics.value[0].stoppedAt.value == remoteStop)
        #expect(!(await h.queue.isPaused))
        await h.queue.waitUntilIdle()

        let m = try #require(try await h.manifests().first)
        #expect(m.id == session.id)
        #expect(m.endedAt != nil)
        #expect(m.detection.stopReason == "callEnded")
        #expect(m.detection.trigger == "micAloneStarts")
        #expect(m.detection.mode == .auto)
        #expect(m.tracks.map(\.name) == [.remote, .mic])
        #expect(m.tracks[0].duration == 61)   // fake stats report 0, so the clock's length is used
        #expect(m.tracks[0].rebuilds == 1)
        #expect(m.tracks[0].peakDB == -12)
        // Enqueued: the queue ran and recorded that no speech engine was available.
        guard case .unavailable = m.transcript else { Issue.record("not processed: \(m.transcript)"); return }
    }

    @Test func tooShortGoesToTheTrash() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(7, [.stopRecording(reason: .callEnded)], processes: [])
        #expect(h.controller.state == .listening)
        #expect(try await h.manifests().isEmpty)
        #expect(await h.queue.pending().isEmpty)
        #expect(!(await h.queue.isPaused))
    }

    /// A recording the user kept is never trashed for being short.
    @Test func keptShortCallIsKept() async throws {
        let h = try await Harness(mode: .ask)
        await h.start()
        h.controller.keep()
        await h.tick(7, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        #expect(try await h.manifests().count == 1)
    }

    /// The Ask countdown running out is not the user choosing: a short call
    /// nobody answered for is still trashed (§2).
    @Test func unansweredShortCallIsTrashed() async throws {
        let h = try await Harness(mode: .ask)
        await h.start()
        await h.tick(5)
        #expect(h.controller.state == .recording(try #require(h.session)))
        await h.tick(7, [.stopRecording(reason: .callEnded)], processes: [])
        #expect(h.controller.state == .listening)
        #expect(try await h.manifests().isEmpty)
    }

    /// The detector discards a short call as `.tooShort` without knowing the
    /// user kept it or pressed Record: the controller keeps it anyway.
    @Test(arguments: [SessionController.Mode.ask, .manual])
    func detectorTooShortNeverTrashesAChosenRecording(mode: SessionController.Mode) async throws {
        let h = try await Harness(mode: mode)
        if mode == .manual {
            h.controller.startManually(target: Harness.zoom)
            await h.controller.settle()
        } else {
            await h.start()
            h.controller.keep()
        }
        await h.tick(7, [.discardRecording(reason: .tooShort)], processes: [])
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first)
        #expect(m.detection.stopReason == "callEnded")
    }

    @Test func detectorTooShortTrashesAnUnansweredRecording() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(7, [.discardRecording(reason: .tooShort)], processes: [])
        #expect(try await h.manifests().isEmpty)
    }

    /// Quitting mid-call: stopAndWait closes the session before returning.
    @Test func stopAndWaitFinishesTheSession() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(30)
        await h.controller.stopAndWait()
        #expect(h.controller.state != .finishing)
        let m = try #require(try await h.manifests().first)
        #expect(m.endedAt != nil)
        #expect(m.detection.stopReason == "user")
    }

    @Test func minimumLengthComesFromSettings() async throws {
        let h = try await Harness(mode: .auto)
        h.settings.value.minKeepSeconds = 5
        await h.start()
        await h.tick(7, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        #expect(try await h.manifests().count == 1)
    }

    @Test func discardTrashesAndStaysQuietUntilTheAppIsIdle() async throws {
        let h = try await Harness(mode: .ask)
        await h.start()
        h.controller.discard()
        await h.controller.settle()
        #expect(h.controller.state == .listening)
        #expect(try await h.manifests().isEmpty)

        // The call is still going: the detector asks again, the controller does not start.
        await h.start()
        #expect(h.session == nil)
        #expect(h.recorders.remotes.value.count == 1)

        // Once Zoom has been idle for the stop window, a new call records again.
        await h.tick(3, processes: [])
        await h.tick(4, processes: [])
        await h.start()
        #expect(h.session != nil)
        #expect(h.recorders.remotes.value.count == 2)
    }

    @Test func neverForAppDeniesAndRebuildsTheDetector() async throws {
        let h = try await Harness(mode: .ask)
        await h.start()
        h.controller.neverForApp()
        await h.controller.settle()
        #expect(h.settings.value.deniedApps == ["zoom"])
        #expect(try await h.manifests().isEmpty)
        let lastCatalog = try #require(h.script.builtWith.value.last)
        #expect(!lastCatalog.apps.contains { $0.id == "zoom" })
        #expect(h.controller.recordableApps().isEmpty)
    }

    @Test func userStopKeepsTheSessionAndDoesNotRestartIt() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(30)
        h.controller.stop()
        await h.controller.settle()
        await h.start()
        #expect(h.session == nil)
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first)
        #expect(m.detection.stopReason == "user")
    }

    /// A Stop or Don't record answered for one session must not land on the
    /// next one, which may already be recording when the chain gets to it.
    @Test func aLateSkipOrStopNeverReachesTheNextSession() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(30)
        let first = try #require(h.session)
        h.controller.stop()
        h.controller.startManually(target: Harness.zoom)
        h.controller.discard()   // aimed at `first`, which the stop already ended
        await h.controller.settle()
        let second = try #require(h.session, "the new recording was discarded")
        #expect(second.id != first.id)

        h.controller.discard()   // aimed at `second`: trashed
        h.controller.startManually(target: Harness.zoom)
        h.controller.stop()      // aimed at `second` too: the third keeps recording
        await h.controller.settle()
        let third = try #require(h.session, "the new recording was stopped")
        #expect(third.id != second.id)
        let ids = Set(try await h.manifests().map(\.id))
        #expect(ids == [first.id, third.id])
    }

    /// Stop pressed right after Record, before the recording has started, stops it.
    @Test func stopDuringStartStopsTheNewRecording() async throws {
        let h = try await Harness(mode: .manual)
        h.controller.startManually(target: Harness.zoom)
        h.controller.stop()
        await h.controller.settle()
        #expect(h.session == nil)
        #expect(h.recorders.remotes.value.count == 1)
        #expect(h.recorders.remotes.value[0].stoppedAt.value != nil)
    }

    @Test func manualModeWaitsForTheUser() async throws {
        let h = try await Harness(mode: .manual)
        await h.start()
        #expect(h.controller.state == .detected(Harness.zoom))
        #expect(h.recorders.remotes.value.isEmpty)

        h.controller.startManually(target: Harness.zoom)
        await h.controller.settle()
        let session = try #require(h.session)
        #expect(h.controller.state == .recording(session))
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first)
        #expect(m.detection.mode == .manual)
        #expect(m.detection.trigger == "manual")
    }

    @Test func manualDetectionClearsWhenTheCallGoesAway() async throws {
        let h = try await Harness(mode: .manual)
        await h.start()
        await h.tick(3, processes: [])
        #expect(h.controller.state == .detected(Harness.zoom))
        await h.tick(4, processes: [])
        #expect(h.controller.state == .listening)
    }

    @Test func backToBackCallsBecomeTwoSessions() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let first = try #require(h.session)
        await h.tick(40)
        await h.tick(1, [.stopRecording(reason: .newCallStarted),
                         .startRecording(target: Harness.zoom, trigger: "output+mic")])
        let second = try #require(h.session)
        #expect(second.id != first.id)
        #expect(second.folder != first.folder)
        #expect(h.recorders.remotes.value.count == 2)
        #expect(await h.queue.isPaused)

        await h.tick(40, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        let manifests = try await h.manifests()
        #expect(manifests.count == 2)
        #expect(Set(manifests.compactMap(\.detection.stopReason)) == ["newCallStarted", "callEnded"])
    }

    @Test func detectorDiscardTrashes() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        await h.tick(90, [.discardRecording(reason: .falsePositiveScreenSharing)])
        #expect(h.controller.state == .listening)
        #expect(try await h.manifests().isEmpty)
    }

    @Test func levelsReachTheUIAndTheDetector() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let session = try #require(h.session)
        h.controller.levelArrived(-40, track: .mic, session: session.id)
        h.controller.levelArrived(-30, track: .remote, session: session.id)
        #expect(h.controller.micLevel == -40)
        #expect(h.controller.remoteLevel == -30)
        #expect(h.script.levels.value.isEmpty, "the detector gets levels on the once-a-second beat")
        h.controller.levelTick(session: session.id)
        #expect(h.script.levels.value == [-30])
        // A silent remote track still gets its beat.
        h.controller.levelTick(session: session.id)
        #expect(h.script.levels.value == [-30, -30])
        h.controller.levelTick(session: UUID())
        #expect(h.script.levels.value.count == 2)

        await h.tick()
        let state = try #require(h.script.recordingStates.value.last ?? nil)
        #expect(state.remoteEverHadSound)
        #expect(state.target == Harness.zoom)
        // Levels from an older session are ignored.
        h.controller.levelArrived(-10, track: .remote, session: UUID())
        #expect(h.controller.remoteLevel == -30)
    }

    @Test func suspectedPermissionAlertsOncePerLaunchAndFlagsTheSession() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let session = try #require(h.session)
        h.controller.healthArrived(.suspectNoPermission, track: .remote, session: session.id)
        #expect(h.controller.showSystemAudioAlert)
        #expect(h.controller.healthWarning == .suspectNoPermission)
        h.controller.showSystemAudioAlert = false
        await h.tick(1, [.warnNoPermission])
        #expect(!h.controller.showSystemAudioAlert)

        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        #expect(h.controller.healthWarning == nil)
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first)
        #expect(m.detection.healthFlags == ["suspectNoPermission"])
    }

    @Test func failedRemoteTrackReportsAndLeavesNothingBehind() async throws {
        let h = try await Harness(mode: .auto)
        h.recorders.failRemote.value = true
        await h.start()
        #expect(h.controller.state == .listening)
        #expect(h.controller.lastError?.contains("tap refused") == true)
        #expect(try await h.manifests().isEmpty)
        #expect(!(await h.queue.isPaused))
    }

    @Test func missingMicRecordsTheRemoteSideOnly() async throws {
        let h = try await Harness(mode: .auto)
        h.recorders.failMic.value = true
        await h.start()
        #expect(h.session != nil)
        #expect(h.controller.lastError != nil)
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first)
        #expect(m.tracks.map(\.name) == [.remote])
        #expect(m.detection.healthFlags == ["micUnavailable"])
    }

    @Test func pausedDetectionStartsNothingButFinishesTheCurrentCall() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        h.controller.stopListening()
        #expect(h.session != nil)
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        #expect(h.controller.state == .idle)
        await h.start()
        #expect(h.controller.state == .idle)
        h.controller.startListening()
        #expect(h.controller.state == .listening)
    }

    @Test func recordableAppsComeFromTheLatestSnapshot() async throws {
        let h = try await Harness(mode: .manual)
        let chromeHelper = AudioProcessInfo(objectID: 77, pid: 901, parentPID: 900, bundleID: "com.google.Chrome.helper",
                                            name: "Google Chrome Helper", isUsingMic: true, isOutputting: true)
        let music = AudioProcessInfo(objectID: 78, pid: 950, parentPID: 1, bundleID: "com.apple.Music",
                                     name: "Music", isUsingMic: false, isOutputting: true)
        let idleTeams = AudioProcessInfo(objectID: 79, pid: 960, parentPID: 1, bundleID: "com.microsoft.teams2",
                                         name: "Microsoft Teams", isUsingMic: false, isOutputting: false)
        await h.tick(1, processes: [Harness.zoomInCall, chromeHelper, music, idleTeams])
        let apps = h.controller.recordableApps()
        #expect(Set(apps.map(\.catalogID)) == ["zoom", "chrome", "teams"], "idle catalog apps are offered too")
        let chrome = try #require(apps.first { $0.catalogID == "chrome" })
        #expect(chrome.pid == 900)
        #expect(chrome.objectIDs == [77])
    }

    @Test func remoteRebuildReResolvesTheTargetsObjects() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let targets = try #require(h.recorders.remotes.value.first?.targets)
        #expect(targets.objectIDs == [42])
        // Zoom restarted its audio: a new object for the same app.
        let restarted = AudioProcessInfo(objectID: 43, pid: 501, parentPID: 1, bundleID: "us.zoom.xos",
                                         name: "zoom.us", isUsingMic: true, isOutputting: true)
        h.source.current.value = AudioSnapshot(time: 0, processes: [restarted])
        #expect(targets.resolve() == [43])
    }

    @Test func interruptedSessionsAreClosedAndQueued() async throws {
        let h = try await Harness(mode: .auto)
        let orphan = try await h.store.create(app: "Calltap Test Call", bundleID: "us.zoom.xos",
                                              detection: DetectionInfo(mode: .auto, trigger: "output+mic"))
        await h.controller.recoverInterruptedSessions()
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.manifests().first { $0.id == orphan.id })
        #expect(m.endedAt != nil)
        #expect(m.detection.stopReason == "interrupted")
        #expect(m.detection.healthFlags.contains("interrupted"))
    }

    @Test func browserSettingsAndTheMergedCatalogReachTheMonitor() async throws {
        let h = try await Harness(mode: .auto)
        #expect(h.source.hintSources == BrowserHintSources(appleEvents: true, accessibility: false))
        #expect(h.source.catalog.apps.contains { $0.id == "zoom" })
        h.settings.value.browserAccessibilityHints = true
        h.settings.value.browserAppleEventsHints = false
        #expect(h.source.hintSources == BrowserHintSources(appleEvents: false, accessibility: true))
        h.settings.value.deniedApps = ["zoom"]
        h.settings.value.userApps = [AppCatalog.Entry(id: "user.example", name: "Example Phone", kind: .app,
                                                      bundleIDs: ["com.example.phone"], micAloneStarts: false)]
        #expect(!h.source.catalog.apps.contains { $0.id == "zoom" })
        #expect(h.source.catalog.apps.contains { $0.id == "user.example" })
    }

    @Test func automationConsentRequestsReachTheUI() async throws {
        let h = try await Harness(mode: .auto)
        let ask = try #require(h.source.onAutomationConsentNeeded)
        ask("com.google.Chrome")
        for _ in 0..<50 where h.controller.automationConsentNeeded == nil { await Task.yield() }
        #expect(h.controller.automationConsentNeeded == "com.google.Chrome")
    }

    @Test func detectionTraceHoldsSnapshotsAndLevelsAndReplays() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let session = try #require(h.session)
        h.controller.levelArrived(-25, track: .remote, session: session.id)
        h.controller.levelTick(session: session.id)
        await h.tick()
        let url = h.root.appendingPathComponent("trace.jsonl")
        try h.controller.saveDetectionTrace(to: url)
        let entries = try DetectionTrace.read(url)
        #expect(entries.count == 2)
        #expect(entries.last?.levels.map(\.remoteDB) == [-25])
        #expect(entries.allSatisfy { $0.snapshot.processes == [Harness.zoomInCall] })
        // The real detector reads it back.
        _ = DetectionTrace.replay(entries, catalog: try AppCatalog.bundled())
    }

    @Test func micInputDevicesGoInTheManifest() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        var stats = TrackStats(duration: 31, peakDB: -20)
        stats.inputDevices = ["MacBook Pro Microphone", "AirPods Pro"]
        h.recorders.mics.value[0].stats.value = stats
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        let m = try #require(try await h.manifests().first)
        #expect(m.tracks.first { $0.name == .mic }?.inputDevice == "MacBook Pro Microphone → AirPods Pro")
        #expect(m.tracks.first { $0.name == .remote }?.inputDevice == nil)
    }

    @Test func aNewLibraryFolderIsUsedAtOnceWhenIdle() async throws {
        let h = try await Harness(mode: .auto)
        let moved = h.root.appendingPathComponent("Moved Library", isDirectory: true)
        h.settings.value.libraryPath = moved.path
        await h.controller.settle()
        #expect(h.controller.store.root.standardizedFileURL == moved.standardizedFileURL)
        #expect(await h.queue.store.root.standardizedFileURL == moved.standardizedFileURL)
        await h.start()
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        await h.queue.waitUntilIdle()
        #expect(try await h.controller.store.all().count == 1)
        #expect(try await h.store.all().isEmpty, "nothing lands in the old library")
    }

    @Test func aNewLibraryFolderWaitsForTheCallInProgress() async throws {
        let h = try await Harness(mode: .auto)
        await h.start()
        let moved = h.root.appendingPathComponent("Moved Library", isDirectory: true)
        h.settings.value.libraryPath = moved.path
        await h.controller.settle()
        #expect(h.controller.store.root == h.store.root, "not while recording")
        await h.tick(30, [.stopRecording(reason: .callEnded)], processes: [])
        await h.controller.settle()
        #expect(h.controller.store.root.standardizedFileURL == moved.standardizedFileURL)
        await h.queue.waitUntilIdle()
        let m = try #require(try await h.store.all().first, "the call stays where it was recorded")
        guard case .unavailable = m.transcript else { Issue.record("not processed: \(m.transcript)"); return }
    }

    @Test func legacyFoldersImportWithCatalogNames() async throws {
        let h = try await Harness(mode: .auto)
        let legacy = h.root.appendingPathComponent("Prototype", isDirectory: true)
        let folder = legacy.appendingPathComponent("com.microsoft.teams2-2026-11-01T21-53-34Z", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let caf = folder.appendingPathComponent("remote.caf")
        try Data(count: 4096).write(to: caf)   // header only: no audio to read
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: caf.path)

        let dry = try await h.controller.importLegacy(from: legacy, dryRun: true)
        #expect(dry.importedFolders == [folder.lastPathComponent])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("session.json").path))
        let report = try await h.controller.importLegacy(from: legacy)
        #expect(report.imported == 1)
        let m = try SessionManifest.decoder.decode(SessionManifest.self,
                                                   from: Data(contentsOf: folder.appendingPathComponent("session.json")))
        #expect(m.app == "Microsoft Teams")
        #expect(m.bundleID == "com.microsoft.teams2")
    }

    @Test func legacyQueriesResolveByBundleIDIdOrName() throws {
        let catalog = try AppCatalog.bundled()
        #expect(LegacyApps.identity(for: "us.zoom.xos", in: catalog)?.name == "Zoom")
        #expect(LegacyApps.identity(for: "teams", in: catalog)?.bundleID == "com.microsoft.teams2")
        #expect(LegacyApps.identity(for: "avconferenced", in: catalog) == nil, "left to the importer's table")
    }

    @Test func monitorFailureIsReported() async throws {
        let h = try await Harness(mode: .auto)
        let source = FakeSource()
        source.startError.value = "Core Audio said no"
        let controller = SessionController(settings: h.settings, store: h.store, catalog: try AppCatalog.bundled(),
                                           source: source, recorders: h.recorders, queue: h.queue, clock: h.clock,
                                           hostTime: { 0 }, makeDetector: h.script.factory)
        let orphan = try await h.store.create(app: "Calltap Test Call", bundleID: "us.zoom.xos",
                                              detection: DetectionInfo(mode: .auto, trigger: "output+mic"))
        controller.startListening()
        #expect(controller.state == .idle)
        #expect(controller.lastError?.contains("Core Audio said no") == true)
        // A session cut off by a crash is still closed out and queued.
        await controller.settle()
        let m = try #require(try await h.manifests().first { $0.id == orphan.id })
        #expect(m.endedAt != nil)
        #expect(m.detection.stopReason == "interrupted")
    }
}

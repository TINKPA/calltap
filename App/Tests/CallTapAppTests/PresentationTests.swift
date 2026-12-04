import CallTapCore
import Detection
import Foundation
import Recording
import Testing
@testable import CallTapApp

@MainActor @Suite struct PresentationTests {
    func manifest(transcript: ArtifactStatus = .pending, summary: ArtifactStatus = .pending) -> SessionManifest {
        var m = SessionManifest(app: "Zoom", bundleID: "us.zoom.xos", startedAt: Date(timeIntervalSince1970: 0),
                                detection: DetectionInfo(mode: .ask, trigger: "t"))
        m.transcript = transcript
        m.summary = summary
        return m
    }

    @Test func titlePrefersUserThenSummaryThenApp() {
        var m = manifest()
        #expect(SessionPresentation.title(m, summaryTitle: nil) == "Zoom call")
        #expect(SessionPresentation.title(m, summaryTitle: " Budget ") == "Budget")
        m.userTitle = "Mine"
        #expect(SessionPresentation.title(m, summaryTitle: "Budget") == "Mine")
        m.userTitle = "  "
        #expect(SessionPresentation.title(m, summaryTitle: nil) == "Zoom call")
    }

    @Test func durationFromEndOrTracks() {
        var m = manifest()
        #expect(SessionPresentation.duration(m) == nil)
        m.tracks = [TrackEntry(name: .mic, file: "mic.caf", duration: 30)]
        #expect(SessionPresentation.duration(m) == 30)
        m.endedAt = m.startedAt.addingTimeInterval(90)
        #expect(SessionPresentation.duration(m) == 90)
    }

    @Test func processingState() {
        let done = ArtifactStatus.done(file: "t.md", engine: "e", locale: nil)
        let id = UUID()
        func p(_ m: SessionManifest, _ u: PostProcessingQueue.Update? = nil, queued: Bool = false, live: Bool = false)
            -> ProcessingState { SessionPresentation.processing(m, update: u, queued: queued, live: live) }
        #expect(p(manifest(), live: true) == .recording)
        #expect(p(manifest()) == .notTranscribed)
        #expect(p(manifest(), queued: true) == .queued)
        #expect(p(manifest(transcript: done)) == .transcribed)
        #expect(p(manifest(transcript: done, summary: done)) == .summarized)
        #expect(p(manifest(transcript: .failed(message: "x"))) == .failed("x"))
        #expect(p(manifest(transcript: .unavailable(reason: "r"))) == .unavailable("r"))
        let working = PostProcessingQueue.Update(sessionID: id, step: .transcribe, fraction: 0.5, finished: false, error: nil)
        #expect(p(manifest(), working) == .working(.transcribe, fraction: 0.5))
        let failed = PostProcessingQueue.Update(sessionID: id, step: .summarize, fraction: nil, finished: true, error: "boom")
        #expect(p(manifest(transcript: done), failed) == .failed("boom"))
        let finished = PostProcessingQueue.Update(sessionID: id, step: nil, fraction: nil, finished: true, error: nil)
        #expect(p(manifest(transcript: done), finished) == .transcribed)
    }

    @Test func warnings() {
        var m = manifest(summary: .failed(message: "no model"))
        m.detection.healthFlags = [SessionPresentation.suspectNoPermissionFlag]
        m.tracks = [TrackEntry(name: .remote, file: "remote.caf", duration: 10, peakDB: -120)]
        m.hook = HookStatus(exitCode: 1, stderrTail: "", duration: 1, timedOut: false, ranAt: Date())
        let w = SessionPresentation.warnings(m)
        // The silent-track warning is folded into the permission warning.
        #expect(w.count == 3)
        m.detection.healthFlags = []
        #expect(SessionPresentation.warnings(m).count == 3)
        #expect(SessionPresentation.warnings(manifest()).isEmpty)
    }

    @Test func callNouns() {
        func t(_ id: String, _ kind: CallTarget.Kind) -> CallTarget {
            CallTarget(catalogID: id, appName: "X", bundleID: "b", kind: kind, pid: 1, objectIDs: [])
        }
        #expect(CallNoun.of(t("facetime", .app)) == .call)
        #expect(CallNoun.of(t("wechat", .chat)) == .call)
        #expect(CallNoun.of(t("zoom", .meeting)) == .meeting)
        #expect(CallNoun.of(t("chrome", .browser)) == .meeting)
        #expect(CallNoun.of(t("slack", .chat)) == .huddle)
        #expect(CallNoun.meeting.recordingTitle("Zoom") == "Recording Zoom meeting")
        #expect(CallNoun.huddle.detectedTitle("Slack") == "Slack huddle detected")
    }

    @Test func liveStatusFromControllerState() {
        let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "b", kind: .meeting, pid: 1, objectIDs: [])
        let session = SessionController.Session(id: UUID(), target: target, startedAt: Date(), folder: URL(fileURLWithPath: "/"))
        #expect(LiveStatus(.idle) == .paused)
        #expect(LiveStatus(.listening) == .listening)
        #expect(LiveStatus(.pending(session)).isRecording)
        #expect(LiveStatus(.recording(session)).symbol == "record.circle.fill")
        #expect(LiveStatus(.detected(target)).target == target)
        #expect(!LiveStatus(.finishing).isRecording)
    }

    @Test func levelsAndClocks() {
        #expect(LevelScale.fraction(-120) == 0)
        #expect(LevelScale.fraction(0) == 1)
        #expect(LevelScale.fraction(-30) == 0.5)
        #expect(LevelScale.fraction(.nan) == 0)
        #expect(Formatters.clock(724) == "12:04")
        #expect(Formatters.clock(3729) == "1:02:09")
        #expect(Formatters.clock(-5) == "0:00")
    }

    @Test func soloBeatsMute() {
        #expect(TwoTrackPlayer.isAudible(.remote, muted: [], solo: nil))
        #expect(!TwoTrackPlayer.isAudible(.remote, muted: [.remote], solo: nil))
        #expect(TwoTrackPlayer.isAudible(.remote, muted: [.remote], solo: .remote))
        #expect(!TwoTrackPlayer.isAudible(.mic, muted: [], solo: .remote))
    }

    @Test func searchMatchesTitleAndApp() {
        let item = SessionListItem(id: UUID(), title: "Budget review", app: "Zoom", bundleID: "", startedAt: Date(),
                                   duration: nil, processing: .queued, warnings: [])
        #expect(LibrarySearch.filter([item], query: "budget").count == 1)
        #expect(LibrarySearch.filter([item], query: "zoo").count == 1)
        #expect(LibrarySearch.filter([item], query: "teams").isEmpty)
        #expect(LibrarySearch.filter([item], query: " ").count == 1)
    }

    @Test func userAppEntry() throws {
        let entry = try #require(AppCatalog.Entry.userApp(bundleID: "com.example.phone", name: "Phone"))
        #expect(entry.id == "user.com.example.phone")
        #expect(entry.bundleIDs == ["com.example.phone"])
        #expect(!entry.micAloneStarts)
    }

    @Test func settingsHelpers() {
        var tuning = DetectorTuning.default
        tuning.minKeepSeconds = 60
        #expect(AdvancedPane.isDefault(tuning))
        tuning.idleLimit = 9
        #expect(!AdvancedPane.isDefault(tuning))
        let approval = PermissionMapper.launchAtLogin(.requiresApproval)
        #expect(GeneralPane.loginToggleOn(approval))
        #expect(!GeneralPane.loginToggleOn(PermissionMapper.launchAtLogin(.notRegistered)))
        #expect(TranscriptionPane.sortedLocales(["en-US"], current: "zh-CN").count == 2)
    }

    @Test func snapshotArguments() {
        #expect(SnapshotRunner.Request(arguments: ["app"]) == nil)
        let r = SnapshotRunner.Request(arguments: ["app", "--snapshot", "/tmp/x", "--snapshot-language", "en"])
        #expect(r?.directory.path == "/tmp/x")
        #expect(r?.language == "en")
    }
}

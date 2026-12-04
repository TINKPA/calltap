import CallTapCore
import CoreAudio
import Detection
import Foundation
import Testing

private func process(_ obj: AudioObjectID, _ pid: pid_t, _ bundle: String, name: String = "", parent: pid_t = 1,
                     mic: Bool = false, out: Bool = false) -> AudioProcessInfo {
    AudioProcessInfo(objectID: obj, pid: pid, parentPID: parent, bundleID: bundle, name: name,
                     isUsingMic: mic, isOutputting: out)
}

/// Steps the detector once a second over `range`, playing a controller that records whatever starts.
private struct Harness {
    var detector: CallDetector
    var recording: RecordingState?
    var log: [(TimeInterval, DetectorAction)] = []

    init(tuning: DetectorTuning = .default) throws {
        detector = CallDetector(catalog: try AppCatalog.bundled(), tuning: tuning)
        detector.ownPIDs = [99]
    }

    mutating func run(_ range: ClosedRange<Int>, record: Bool = true, screenSharing: Bool = false,
                      assertions: [pid_t: [PowerAssertion]] = [:], _ processes: (Int) -> [AudioProcessInfo]) {
        for t in range {
            let snapshot = AudioSnapshot(time: Double(t), processes: processes(t), screenSharingActive: screenSharing,
                                         powerAssertions: assertions)
            for action in detector.step(snapshot, recording: recording) {
                log.append((Double(t), action))
                switch action {
                case let .startRecording(target, _) where record: recording = RecordingState(target: target, startedAt: Double(t))
                case .stopRecording, .discardRecording: recording = nil
                default: break
                }
            }
        }
    }

    var starts: [TimeInterval] { log.compactMap { if case .startRecording = $0.1 { $0.0 } else { nil } } }
}

@Test func ownProcessNeverPassesTheMicGate() throws {
    var h = try Harness()
    h.run(0...10) { _ in
        [process(80, 1200, "com.tencent.xinWeChat", out: true),
         process(5, 99, "", name: "calltap", mic: true),
         process(6, 98, CallTapIdentity.appBundleID + ".dev", mic: true)]
    }
    #expect(h.log.isEmpty)
}

/// Manual mode (nothing records) and a user who pressed Stop mid-call: the same call is announced once.
@Test func announcedCallIsNotAnnouncedAgainUntilIdle() throws {
    var h = try Harness()
    let zoom = { (on: Bool) in [process(90, 2000, "us.zoom.xos", mic: on, out: on)] }
    h.run(0...30, record: false) { _ in zoom(true) }
    #expect(h.starts == [2])
    h.run(31...35, record: false) { _ in zoom(false) }
    h.run(36...40, record: false) { _ in zoom(true) }
    #expect(h.starts == [2], "a 5 s pause is still the same call")
    h.run(41...47, record: false) { _ in zoom(false) }
    h.run(48...52, record: false) { _ in zoom(true) }
    #expect(h.starts == [2, 50])
}

@Test func userStopDoesNotRestartTheSameCall() throws {
    var h = try Harness()
    let call = { (_: Int) in [process(61, 897, "com.apple.avconferenced", mic: true, out: true)] }
    h.run(0...10, call)
    #expect(h.recording != nil)
    h.recording = nil   // the user pressed Stop
    h.run(11...60, call)
    #expect(h.starts == [2])
}

@Test func onlyOneRecordingAtATime() throws {
    var h = try Harness()
    h.run(0...20) { t in
        [process(90, 2000, "us.zoom.xos", mic: true, out: true),
         process(80, 1200, "com.tencent.xinWeChat", mic: t > 5, out: t > 5)]
    }
    #expect(h.starts == [2])
}

@Test func browserWithoutHintsWaitsThreeSeconds() throws {
    var h = try Harness()
    h.run(0...10) { t in
        [process(200, 7000, "com.microsoft.edgemac", name: "Microsoft Edge"),
         process(201, 7010, "com.microsoft.edgemac.helper", parent: 7000, mic: t >= 2, out: t >= 2)]
    }
    #expect(h.starts == [5])
    guard case let .startRecording(target, trigger)? = h.log.first?.1 else { Issue.record("no start"); return }
    #expect(trigger == DetectionTrigger.browserMicAndOutput)
    #expect(target.objectIDs == [200, 201] && target.pid == 7000 && target.kind == .browser)
}

/// Arc's helper bundle ID differs in case from the app's (`browser` vs `Browser`).
@Test func arcHelperIsAttributedCaseInsensitively() throws {
    let catalog = try AppCatalog.bundled()
    let processes = [process(300, 8000, "company.thebrowser.Browser", name: "Arc"),
                     process(301, 8010, "company.thebrowser.browser.helper", parent: 8000, mic: true, out: true)]
    let targets = catalog.recordableTargets(in: processes)
    #expect(targets.map(\.catalogID) == ["arc"])
    #expect(targets.first?.objectIDs == [300, 301])
}

/// A headless or second Chrome instance never merges with the first; helpers group by parent PID.
@Test func chromeInstancesStaySeparate() throws {
    let catalog = try AppCatalog.bundled()
    let processes = [process(128, 100, "com.google.Chrome", name: "Google Chrome"),
                     process(129, 101, "com.google.Chrome.helper", parent: 100),
                     process(140, 201, "com.google.Chrome.helper", parent: 200, out: true)]
    let targets = catalog.recordableTargets(in: processes).filter { $0.catalogID == "chrome" }
    #expect(Set(targets.map(\.objectIDs)) == [[128, 129], [140]])
    #expect(targets.first { $0.objectIDs == [140] }?.pid == 200)
}

@Test func tapTargetsReResolveAfterRestart() throws {
    let catalog = try AppCatalog.bundled()
    let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                            pid: 2000, objectIDs: [90])
    let after = [process(95, 2100, "us.zoom.xos", mic: true), process(96, 2110, "us.zoom.caphost", parent: 2100)]
    #expect(catalog.objectIDs(for: target, in: after) == [95, 96])
    let manual = CallTarget(catalogID: "custom", appName: "Tool", bundleID: "", kind: .app, pid: 4242, objectIDs: [7])
    #expect(catalog.objectIDs(for: manual, in: [process(8, 4242, "", out: true)]) == [8])
}

@Test func continuityCallIsLabelledPhone() throws {
    var h = try Harness()
    h.run(0...3) { _ in
        [process(61, 897, "com.apple.avconferenced", mic: true, out: true),
         process(70, 900, "com.apple.mobilephone", name: "Phone")]
    }
    guard case let .startRecording(target, _)? = h.log.first?.1 else { Issue.record("no start"); return }
    #expect(target.appName == "Phone" && target.bundleID == "com.apple.avconferenced")
}

/// A suppressed app comes back as soon as it outputs (a real FaceTime call during Screen Sharing).
@Test func suppressionLiftsWhenTheAppOutputs() throws {
    var tuning = DetectorTuning()
    tuning.noRemoteSeconds = 10
    var h = try Harness(tuning: tuning)
    h.detector.observeLevels(remoteDB: -120, micDB: -40, health: .ok, at: 0)
    h.run(0...1, screenSharing: true) { _ in [process(61, 897, "com.apple.avconferenced", mic: true)] }
    for t in 2...20 {
        h.detector.observeLevels(remoteDB: -120, micDB: -40, health: .ok, at: Double(t))
        h.run(t...t, screenSharing: true) { _ in [process(61, 897, "com.apple.avconferenced", mic: true)] }
    }
    #expect(h.detector.suppressedBundleIDs == ["com.apple.avconferenced"])
    h.run(21...24, screenSharing: true) { _ in [process(61, 897, "com.apple.avconferenced", mic: true, out: true)] }
    #expect(h.detector.suppressedBundleIDs.isEmpty)
    #expect(h.log.map(\.1).contains(.unsuppress(bundleID: "com.apple.avconferenced")))
    #expect(h.starts == [2, 23])
}

/// Without level readings the guard cannot know the remote side was silent, so it never discards.
@Test func screenSharingGuardNeedsLevels() throws {
    var h = try Harness()
    h.run(0...200, screenSharing: true) { _ in [process(61, 897, "com.apple.avconferenced", mic: true)] }
    #expect(h.log.count == 1)
}

/// The guard is only for avconferenced; Zoom with Screen Sharing on keeps recording in silence.
@Test func screenSharingGuardIgnoresOtherApps() throws {
    var h = try Harness()
    for t in 0...200 {
        h.detector.observeLevels(remoteDB: -120, micDB: -40, health: .ok, at: Double(t))
        h.run(t...t, screenSharing: true) { _ in [process(90, 2000, "us.zoom.xos", mic: true)] }
    }
    #expect(h.log.count == 1)
}

@Test func permissionWarningIsShownOncePerLaunch() throws {
    var h = try Harness()
    let call = { (on: Bool) in [process(61, 897, "com.apple.avconferenced", mic: on, out: on)] }
    for t in 0...40 {
        h.detector.observeLevels(remoteDB: -120, micDB: -40, health: t > 10 ? .suspectNoPermission : .ok, at: Double(t))
        h.run(t...t) { t in call(t < 20 || t > 30) }
    }
    let warnings = h.log.filter { $0.1 == .warnNoPermission }
    #expect(warnings.count == 1)
    #expect(h.starts == [2, 33])
}

/// The caller applies actions asynchronously; a closed session it still reports must not be stopped twice.
@Test func staleRecordingIsNotClosedTwice() throws {
    var detector = CallDetector(catalog: try AppCatalog.bundled())
    let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                            pid: 2000, objectIDs: [90])
    let stale = RecordingState(target: target, startedAt: 0)
    var actions: [DetectorAction] = []
    for t in 0...30 {
        let processes = t < 20 ? [process(90, 2000, "us.zoom.xos", mic: true)] : []
        actions += detector.step(AudioSnapshot(time: Double(t), processes: processes), recording: stale)
    }
    #expect(actions == [.stopRecording(reason: .callEnded)])
}

@Test func tuningDecodesOlderSettings() throws {
    let tuning = try JSONDecoder().decode(DetectorTuning.self, from: Data(#"{"idleLimit": 9}"#.utf8))
    #expect(tuning.idleLimit == 9)
    #expect(tuning.startConfirm == DetectorTuning.default.startConfirm)
    let roundTrip = try JSONDecoder().decode(DetectorTuning.self, from: JSONEncoder().encode(tuning))
    #expect(roundTrip == tuning)
}

@Test func meetingURLsNeedAnActualMeeting() {
    #expect(MeetingHints.isMeetingURL("https://meet.google.com/abc-defg-hij?authuser=0"))
    #expect(!MeetingHints.isMeetingURL("https://meet.google.com/landing"))
    #expect(MeetingHints.isMeetingURL("https://us02web.zoom.us/wc/123456789/join"))
    #expect(!MeetingHints.isMeetingURL("https://zoom.us/pricing"))
    #expect(MeetingHints.isMeetingURL("https://teams.microsoft.com/v2/"))
    #expect(MeetingHints.isMeetingURL("https://app.slack.com/huddle/T000/C000"))
    #expect(!MeetingHints.isMeetingURL("https://www.youtube.com/watch?v=x"))
    #expect(MeetingHints.fromTabURLs(["https://example.com", "https://meet.google.com/abc-defg-hij"])
            == .meeting(source: .appleEvents, detail: "meet.google.com"))
    #expect(MeetingHints.fromTabURLs(["https://example.com"]) == nil)
    #expect(MeetingHints.isMeetingTitle("Meet – abc-defg-hij"))
    #expect(!MeetingHints.isMeetingTitle("YouTube"))
    #expect(MeetingHints.fromWindows(titles: ["Inbox"], documents: ["https://meet.google.com/abc-defg-hij"])
            == .meeting(source: .accessibility, detail: "meet.google.com"))
}

@Test func describedActionsAreOneLine() {
    let target = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting, pid: 1, objectIDs: [2])
    #expect(DetectorAction.startRecording(target: target, trigger: "output+mic").description
            == "start Zoom (us.zoom.xos, pid 1, objects [2]) by output+mic")
    #expect(!DetectorAction.warnNoPermission.description.contains("\n"))
}

/// Zoom recreating an assertion while audio keeps flowing (video toggled) must not split the call.
@Test func assertionSwapWithoutAPauseIsTheSameCall() throws {
    var h = try Harness()
    for t in 0...60 {
        let id: UInt32 = t < 30 ? 500 : 501
        let assertions: [pid_t: [PowerAssertion]] = t == 30 ? [:] : [2000: [PowerAssertion(id: id, type: "NoDisplaySleepAssertion", name: "Zoom")]]
        h.run(t...t, assertions: assertions) { _ in [process(90, 2000, "us.zoom.xos", mic: true, out: true)] }
    }
    #expect(h.log.count == 1)
}

private let idleZoomTarget = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                                        pid: 2000, objectIDs: [90])

/// "Record…" lists idle apps. A recording started by hand before the call
/// begins must not be stopped (and trashed as too short) 6 s later.
@Test func byHandRecordingOfAnIdleAppWaitsForTheCall() throws {
    var h = try Harness()
    h.recording = RecordingState(target: idleZoomTarget, startedAt: 0)
    h.run(0...60) { _ in [process(90, 2000, "us.zoom.xos")] }
    #expect(h.log.isEmpty, "got \(h.log.map(\.1))")
    h.run(61...100) { _ in [process(90, 2000, "us.zoom.xos", mic: true, out: true)] }
    h.run(101...110) { _ in [process(90, 2000, "us.zoom.xos")] }
    #expect(h.log.map(\.1) == [.stopRecording(reason: .callEnded)])
    #expect(h.log.first?.0 == 107)
}

/// The same by-hand recording still ends when its app quits.
@Test func byHandRecordingOfAnIdleAppEndsWhenTheAppQuits() throws {
    var h = try Harness()
    h.recording = RecordingState(target: idleZoomTarget, startedAt: 0)
    h.run(0...30) { _ in [process(90, 2000, "us.zoom.xos")] }
    h.run(31...40) { _ in [] }
    #expect(h.log.map(\.1) == [.stopRecording(reason: .callEnded)])
}

/// Stopped by the user before the call began: the real call is still announced.
@Test func byHandRecordingStoppedBeforeTheCallDoesNotHideIt() throws {
    var h = try Harness()
    h.recording = RecordingState(target: idleZoomTarget, startedAt: 0)
    h.run(0...10) { _ in [process(90, 2000, "us.zoom.xos")] }
    h.recording = nil   // the user pressed Stop
    h.run(11...20) { _ in [process(90, 2000, "us.zoom.xos", mic: true, out: true)] }
    #expect(h.starts == [13])
}

/// A meeting hint shortens the browser's wait but does not replace its own mic:
/// a video playing in Chrome while another app records is not a call, even
/// with a stray PeerConnection open.
@Test func browserMeetingHintStillNeedsTheBrowsersMic() throws {
    let webRTC: [pid_t: [PowerAssertion]] = [
        7000: [PowerAssertion(id: 9, type: "NoIdleSleepAssertion", name: MeetingHints.webRTCAssertionName)],
    ]
    let chrome = { (mic: Bool) in
        [process(128, 7000, "com.google.Chrome", name: "Google Chrome"),
         process(129, 7010, "com.google.Chrome.helper", parent: 7000, mic: mic, out: true),
         process(140, 7100, "com.apple.VoiceMemos", mic: true)]
    }
    var h = try Harness()
    h.run(0...20, assertions: webRTC) { _ in chrome(false) }
    #expect(h.log.isEmpty, "got \(h.log.map(\.1))")
    h.run(21...30, assertions: webRTC) { _ in chrome(true) }
    #expect(h.starts == [23])
}

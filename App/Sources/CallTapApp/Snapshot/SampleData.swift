import Summary
import AVFoundation
import AudioCapture
import CallTapCore
import Detection
import Foundation
import Recording
import ServiceManagement
import Speech
import UserNotifications

/// Made-up sessions and permission states for `--snapshot`. Nothing here is
/// real user data.
@MainActor
enum SampleData {
    /// A fixed moment, so snapshots do not change from run to run.
    static let now: Date = {
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute) = (2026, 12, 3, 14, 16)
        return Calendar.current.date(from: c) ?? Date()
    }()

    // MARK: Call targets

    static let zoom = CallTarget(catalogID: "zoom", appName: "Zoom", bundleID: "us.zoom.xos", kind: .meeting,
                                 pid: 501, objectIDs: [])
    static let faceTime = CallTarget(catalogID: "facetime", appName: "FaceTime", bundleID: "com.apple.FaceTime",
                                     kind: .app, pid: 502, objectIDs: [])
    static let slack = CallTarget(catalogID: "slack", appName: "Slack", bundleID: "com.tinyspeck.slackmacgap",
                                  kind: .meeting, pid: 503, objectIDs: [])
    static let chrome = CallTarget(catalogID: "chrome", appName: "Google Chrome", bundleID: "com.google.Chrome",
                                   kind: .browser, pid: 504, objectIDs: [])

    // MARK: Sessions

    static func manifest(_ app: String, _ bundleID: String, minutesAgo: Double, length: Double,
                         transcript: ArtifactStatus = .pending, summary: ArtifactStatus = .pending,
                         flags: [String] = [], title: String? = nil) -> SessionManifest {
        var m = SessionManifest(app: app, bundleID: bundleID, startedAt: now.addingTimeInterval(-minutesAgo * 60),
                                detection: DetectionInfo(mode: .ask, trigger: "output+mic", healthFlags: flags))
        m.endedAt = m.startedAt.addingTimeInterval(length * 60)
        m.tracks = [TrackEntry(name: .remote, file: "remote.m4a", duration: length * 60, peakDB: -12, codec: .aac),
                    TrackEntry(name: .mic, file: "mic.m4a", duration: length * 60, peakDB: -9, codec: .aac)]
        m.transcript = transcript
        m.summary = summary
        m.userTitle = title
        return m
    }

    static func withMic(_ m: SessionManifest) -> SessionManifest {
        var m = m
        m.tracks[1].inputDevice = "MacBook Pro Microphone"
        return m
    }

    static func refusedCompression(_ m: SessionManifest) -> SessionManifest {
        var m = m
        m.tracks[0].file = "remote.caf"
        m.tracks[0].codec = .caf
        m.tracks[0].compressionError = "The disk is full."
        return m
    }

    static let doneT = ArtifactStatus.done(file: "transcript.md", engine: "apple.speechtranscriber", locale: "en-US")
    static let doneS = ArtifactStatus.done(file: "summary.md", engine: "apple.foundationmodels", locale: "en-US")

    static let manifests: [SessionManifest] = [
        withMic(manifest("Zoom", "us.zoom.xos", minutesAgo: 75, length: 57, transcript: doneT, summary: doneS)),
        manifest("FaceTime", "com.apple.FaceTime", minutesAgo: 60 * 5, length: 12, transcript: doneT),
        manifest("WeChat", "com.tencent.xinWeChat", minutesAgo: 60 * 26, length: 31),
        refusedCompression(manifest("Microsoft Teams", "com.microsoft.teams2", minutesAgo: 60 * 30, length: 44,
                                    transcript: doneT, summary: .failed(message: "The model is not ready."),
                                    flags: [SessionPresentation.suspectNoPermissionFlag, "micUnavailable"])),
        manifest("Google Chrome", "com.google.Chrome", minutesAgo: 60 * 50, length: 23,
                 transcript: .failed(message: "No speech model for Chinese (China mainland).")),
        manifest("Slack", "com.tinyspeck.slackmacgap", minutesAgo: 60 * 72, length: 8, transcript: doneT,
                 summary: doneS, title: "Design sync"),
    ]

    static var items: [SessionListItem] {
        manifests.enumerated().map { index, m in
            let update: PostProcessingQueue.Update? = index == 2
                ? .init(sessionID: m.id, step: .transcribe, fraction: 0.4, finished: false, error: nil) : nil
            return SessionPresentation.item(m, summaryTitle: index == 0 ? summary.title : nil, update: update,
                                            queued: false, live: false)
        }
    }

    static let summaryMarkdown = """
    # Q4 budget review

    ## Key points
    - Travel is about 12 % over budget, mostly from the Denver conference.
    - The conference trip is cut; two people join remotely instead.
    - Hiring stays on plan for January.

    ## Action items
    - [ ] Mark sends the revised numbers by Wednesday afternoon.
    - [ ] Book the remote passes for the conference.
    - [x] Share the slide deck with finance.
    """

    static let transcriptMarkdown = """
    ## 13:01 · Zoom · 57 min

    **Them** [00:00:04] Hi, thanks for joining. Can everyone hear me?

    **Me** [00:00:09] Loud and clear. I wanted to go over the quarterly budget before Friday.

    **Them** [00:00:17] Sure. Where do we stand on travel?

    **Me** [00:00:21] About twelve percent over, mostly the Denver conference. I'd like to cut that trip and have two people join remotely.

    **Them** [00:00:34] That works for me. Can you send the revised numbers by Wednesday afternoon?

    **Me** [00:00:40] Will do. I'll also share the slide deck with finance today.

    **Them** [00:00:47] Great. Hiring is still on plan for January?

    **Me** [00:00:51] Yes, no changes there.
    """

    static let summary = SummaryDocument(markdown: summaryMarkdown)
    static let transcript = TranscriptDocument(markdown: transcriptMarkdown)

    static func detail(_ m: SessionManifest, transcript: TranscriptDocument?, summary: SummaryDocument?) -> SessionDetail {
        SessionDetail(manifest: m, folder: URL(fileURLWithPath: "/tmp/sample"), transcript: transcript,
                      summary: summary, remoteAudio: nil, micAudio: nil)
    }

    // MARK: Permission states

    enum PermissionPreset: String, CaseIterable {
        /// Everything granted, as after a good onboarding.
        case allowed
        /// First launch: nothing asked yet.
        case fresh
        /// Everything refused.
        case denied
        /// The awkward cases: restricted, test failed, unbundled, downloading.
        case edge
    }

    static func readings(_ preset: PermissionPreset) -> PermissionReadings {
        let safari = KnownBrowser.all[0], chrome = KnownBrowser.all[1], firefox = KnownBrowser.all[5]
        switch preset {
        case .allowed:
            return PermissionReadings(
                microphone: .authorized, systemAudioPreflight: .unknown, notifications: .authorized,
                speechRecognition: .notDetermined,
                browsers: [.init(browser: safari, running: true, automation: 0),
                           .init(browser: chrome, running: true, automation: 0),
                           .init(browser: firefox, running: false, automation: nil)],
                accessibilityTrusted: false, loginItem: .enabled, speechModel: .ready, appleIntelligence: .ready)
        case .fresh:
            return PermissionReadings(
                microphone: .notDetermined, systemAudioPreflight: .unknown, notifications: .notDetermined,
                speechRecognition: .notDetermined,
                browsers: [.init(browser: safari, running: true, automation: PermissionMapper.aeWouldRequireConsent),
                           .init(browser: chrome, running: false, automation: nil)],
                accessibilityTrusted: false, loginItem: .notRegistered, speechModel: .needsDownload,
                appleIntelligence: .unsupported(reason: SummaryReasons.appleIntelligenceOff))
        case .denied:
            return PermissionReadings(
                microphone: .denied, systemAudioPreflight: .unknown, notifications: .denied,
                speechRecognition: .denied,
                browsers: [.init(browser: safari, running: true, automation: PermissionMapper.aeNotPermitted),
                           .init(browser: chrome, running: true, automation: PermissionMapper.aeNotPermitted)],
                accessibilityTrusted: false, loginItem: .requiresApproval, speechModel: .noEngine,
                appleIntelligence: .unsupported(reason: "This Mac does not support Apple Intelligence."))
        case .edge:
            return PermissionReadings(
                microphone: .restricted, systemAudioPreflight: .unknown, notifications: nil,
                speechRecognition: .restricted,
                browsers: [.init(browser: safari, running: true, automation: PermissionMapper.aeNoAnswer),
                           .init(browser: chrome, running: true, automation: -1708)],
                accessibilityTrusted: true, loginItem: .notFound, speechModel: .needsDownload,
                appleIntelligence: .needsDownload)
        }
    }

    static func context(_ preset: PermissionPreset) -> PermissionContext {
        let language = PermissionCenter.languageName("en-US")
        switch preset {
        case .allowed:
            return PermissionContext(languageName: language,
                                     lastSelfTest: SelfTestRecord(outcome: .passed(peakDB: -38), date: now))
        case .fresh:
            return PermissionContext(languageName: language)
        case .denied:
            return PermissionContext(accessibilityHints: true, languageName: PermissionCenter.languageName("zh-CN"),
                                     lastSelfTest: SelfTestRecord(outcome: .silent, date: now))
        case .edge:
            return PermissionContext(languageName: language,
                                     lastSelfTest: SelfTestRecord(outcome: .failed(message: "The audio device could not start."), date: now),
                                     modelDownload: .downloading(fraction: 0.42))
        }
    }

    static func permissions(_ preset: PermissionPreset) -> [PermissionItem] {
        PermissionMapper.items(readings(preset), context(preset))
    }

    // MARK: Settings

    static var settings: CallTapSettings {
        var s = CallTapSettings()
        s.libraryPath = "~/Documents/CallTap"
        s.transcriptionLocale = "en-US"
        s.hookPath = "~/bin/calltap-hook.sh"
        s.deniedApps = ["telegram"]
        s.userApps = [.userApp(bundleID: "com.example.softphone", name: "Softphone")]
        return s
    }
}

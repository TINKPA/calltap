import AVFoundation
import AudioCapture
import CallTapCore
import Detection
import ServiceManagement
import Speech
import Testing
import UserNotifications
@testable import CallTapApp

@MainActor @Suite struct PermissionMapperTests {
    @Test(arguments: [
        (AVAuthorizationStatus.authorized, PermissionStatus.allowed, [PermissionAction]()),
        (.notDetermined, .notAsked, [.request]),
        (.denied, .denied, [.openSettings]),
        (.restricted, .denied, []),
    ])
    func microphone(_ raw: AVAuthorizationStatus, _ status: PermissionStatus, _ actions: [PermissionAction]) {
        let item = PermissionMapper.microphone(raw)
        #expect(item.status == status)
        #expect(item.actions == actions)
        #expect(item.requirement == .required)
    }

    @Test func systemAudioNeverClaimsAllowedWithoutEvidence() {
        let item = PermissionMapper.systemAudio(preflight: .unknown, lastTest: nil, running: false)
        #expect(item.status == .unknown)
        #expect(item.statusLabel == "Unknown — Run Test")
        #expect(item.actions == [.runTest])
    }

    @Test func systemAudioUsesLastSelfTest() {
        let passed = SelfTestRecord(outcome: .passed(peakDB: -30), date: Date())
        #expect(PermissionMapper.systemAudio(preflight: .unknown, lastTest: passed, running: false).status == .allowed)
        let silent = SelfTestRecord(outcome: .silent, date: Date())
        let item = PermissionMapper.systemAudio(preflight: .unknown, lastTest: silent, running: false)
        #expect(item.status == .needsCheck)
        #expect(item.actions == [.openSettings, .runTest])
        #expect(item.detail != nil)
        let failed = SelfTestRecord(outcome: .failed(message: "x"), date: Date())
        #expect(PermissionMapper.systemAudio(preflight: .unknown, lastTest: failed, running: false).status == .unknown)
    }

    @Test func systemAudioPreflightWinsOverTest() {
        let passed = SelfTestRecord(outcome: .passed(peakDB: -30), date: Date())
        #expect(PermissionMapper.systemAudio(preflight: .denied, lastTest: passed, running: false).status == .denied)
        #expect(PermissionMapper.systemAudio(preflight: .notDetermined, lastTest: nil, running: false).actions == [.request])
        #expect(PermissionMapper.systemAudio(preflight: .granted, lastTest: nil, running: false).status == .allowed)
    }

    @Test func systemAudioPassedTestBeatsNotAsked() {
        // Seen live: preflight kept saying "not asked" after a test captured −26 dB.
        let passed = SelfTestRecord(outcome: .passed(peakDB: -26), date: Date())
        let item = PermissionMapper.systemAudio(preflight: .notDetermined, lastTest: passed, running: false)
        #expect(item.status == .allowed)
        #expect(item.actions == [.runTest])
        let silent = SelfTestRecord(outcome: .silent, date: Date())
        #expect(PermissionMapper.systemAudio(preflight: .notDetermined, lastTest: silent, running: false).status == .notAsked)
    }

    @Test func systemAudioWhileTesting() {
        let item = PermissionMapper.systemAudio(preflight: .unknown, lastTest: nil, running: true)
        #expect(item.actions.isEmpty)
        #expect(item.statusLabel == "Testing…")
    }

    @Test func notificationsWithoutBundleAreUnavailable() {
        #expect(PermissionMapper.notifications(nil).status == .unavailable)
        #expect(PermissionMapper.notifications(.provisional).status == .allowed)
        #expect(PermissionMapper.notifications(.denied).actions == [.openSettings])
        #expect(PermissionMapper.notifications(.notDetermined).actions == [.request])
    }

    @Test func speechRecognitionIsOptional() {
        let item = PermissionMapper.speechRecognition(.notDetermined)
        #expect(item.requirement == .optional)
        #expect(item.status == .notAsked)
    }

    @Test func automationCodes() {
        let chrome = KnownBrowser.all[1]
        func map(_ code: OSStatus?, running: Bool = true) -> PermissionItem {
            PermissionMapper.automation(.init(browser: chrome, running: running, automation: code))
        }
        #expect(map(0).status == .allowed)
        #expect(map(PermissionMapper.aeNotPermitted).status == .denied)
        #expect(map(PermissionMapper.aeWouldRequireConsent).actions == [.request])
        #expect(map(nil, running: false).actions == [.openApp])
        #expect(map(PermissionMapper.aeProcessNotFound).actions == [.openApp])
        #expect(map(-1708).status == .unknown)
        #expect(map(-1708).detail?.contains("-1708") == true)
        // The gate gave up: a prompt is open somewhere. Not "error -1712", and no Request (it would block too).
        let waiting = map(PermissionMapper.aeNoAnswer)
        #expect(waiting.statusLabel == "Waiting")
        #expect(waiting.actions == [.openSettings])
        #expect(PermissionMapper.aeNoAnswer == AutomationPermissionGate.noAnswer)
        let firefox = PermissionMapper.automation(.init(browser: KnownBrowser.all[5], running: true, automation: nil))
        #expect(firefox.status == .unavailable)
    }

    @Test func accessibilityDependsOnTheToggle() {
        #expect(PermissionMapper.accessibility(trusted: true, hintsOn: false).status == .allowed)
        #expect(PermissionMapper.accessibility(trusted: false, hintsOn: true).status == .denied)
        let off = PermissionMapper.accessibility(trusted: false, hintsOn: false)
        #expect(off.status == .notAsked)
        #expect(off.statusLabel == "Off")
    }

    @Test func launchAtLogin() {
        #expect(PermissionMapper.launchAtLogin(.enabled).status == .allowed)
        let approval = PermissionMapper.launchAtLogin(.requiresApproval)
        #expect(approval.status == .needsCheck)
        #expect(approval.actions == [.openSettings])
        #expect(PermissionMapper.launchAtLogin(.notRegistered).actions == [.request])
        #expect(PermissionMapper.launchAtLogin(.notFound).status == .notAsked)
        #expect(PermissionMapper.launchAtLogin(.notFound).actions == [.request])
    }

    @Test func speechModel() {
        var c = PermissionContext(languageName: "English")
        #expect(PermissionMapper.speechModel(.ready, c).status == .allowed)
        #expect(PermissionMapper.speechModel(.needsDownload, c).actions == [.download])
        #expect(PermissionMapper.speechModel(.noEngine, c).status == .unavailable)
        c.modelDownload = .failed("disk full")
        #expect(PermissionMapper.speechModel(.needsDownload, c).detail?.contains("disk full") == true)
        c.modelDownload = .downloading(fraction: 0.4)
        #expect(PermissionMapper.speechModel(.needsDownload, c).status == .downloading)
        #expect(PermissionMapper.speechModel(.needsDownload, c).progress == 0.4)
        #expect(PermissionMapper.speechModel(.needsDownload, c).actions.isEmpty)
        c = PermissionContext(transcriptionEnabled: false)
        let off = PermissionMapper.speechModel(.needsDownload, c)
        #expect(off.requirement == .optional)
        #expect(off.statusLabel == "Transcription off")
    }

    @Test func appleIntelligence() {
        #expect(PermissionMapper.appleIntelligence(.ready, summaryEnabled: true).status == .allowed)
        let no = PermissionMapper.appleIntelligence(.unsupported(reason: "turned off"), summaryEnabled: true)
        #expect(no.status == .unavailable)
        #expect(no.detail == "turned off")
        #expect(PermissionMapper.appleIntelligence(.ready, summaryEnabled: false).requirement == .optional)
    }

    @Test func itemsListEverythingOnceAndRequiredFirst() {
        let items = SampleDataAccess.items(.fresh)
        #expect(Set(items.map(\.id)).count == items.count)
        #expect(items.filter { $0.requirement == .required }.map(\.kind) == [.microphone, .systemAudio])
        #expect(items.contains { $0.kind == .accessibility })
        #expect(items.filter(\.blocksRecording).count == 2)
    }

    @Test func statusBadgesUseTheAgreedWords() {
        #expect(StatusBadge.defaultLabel(.allowed) == "Allowed")
        #expect(StatusBadge.defaultLabel(.denied) == "Not allowed")
        #expect(StatusBadge.defaultLabel(.notAsked) == "Not asked yet")
        #expect(StatusBadge.defaultLabel(.needsCheck) == "Needs check")
        #expect(StatusBadge.color(.allowed) == .green)
        #expect(StatusBadge.color(.denied) == .red)
    }
}

/// SampleData is main-actor isolated.
@MainActor enum SampleDataAccess {
    static func items(_ preset: SampleData.PermissionPreset) -> [PermissionItem] { SampleData.permissions(preset) }
}

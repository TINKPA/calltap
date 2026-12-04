import AVFoundation
import AudioCapture
import CallTapCore
import Foundation
import Recording
import ServiceManagement
import Testing
import UserNotifications
@testable import CallTapApp

/// A system that answers from fixed values and records what was asked.
@MainActor
final class FakeProbes: PermissionProbing {
    var readings: PermissionReadings
    var testOutcome: SelfTestRecord.Outcome = .passed(peakDB: -40)
    var downloadError: Error?
    var registerError: Error?
    private(set) var requested: [String] = []

    init(_ readings: PermissionReadings) { self.readings = readings }

    func read(locale: Locale) async -> PermissionReadings { readings }
    func requestMicrophone() async { requested.append("mic"); readings.microphone = .authorized }
    /// What macOS reports right after asking: "denied" until the banner is answered.
    var notificationsAfterRequest: UNAuthorizationStatus?
    func requestNotifications() async {
        requested.append("notifications")
        if let notificationsAfterRequest { readings.notifications = notificationsAfterRequest }
    }
    func requestSpeechRecognition() async { requested.append("speech") }
    func requestAutomation(browserID: String) async { requested.append("automation." + browserID) }
    func promptAccessibility() { requested.append("accessibility") }
    func registerLoginItem() throws {
        if let registerError { throw registerError }
        readings.loginItem = .enabled
    }
    func unregisterLoginItem() throws { readings.loginItem = .notRegistered }
    func runSystemAudioTest() async -> SelfTestRecord.Outcome { requested.append("selfTest"); return testOutcome }
    /// Progress values reported by the fake download, in order.
    var downloadSteps: [Double] = [0.25, 0.5, 1]
    /// Runs after the progress reports, before the download finishes.
    var midDownload: (@MainActor () async -> Void)?
    func downloadSpeechModel(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        requested.append("download")
        if let downloadError { throw downloadError }
        for step in downloadSteps { progress(step) }
        await midDownload?()
        readings.speechModel = .ready
    }
}

@MainActor @Suite struct PermissionCenterTests {
    let defaults: UserDefaults
    let store: SettingsStore

    init() {
        defaults = UserDefaults(suiteName: "calltap-app-tests-\(UUID().uuidString)")!
        store = SettingsStore(defaults: defaults)
    }

    func center(_ probes: FakeProbes) -> PermissionCenter {
        PermissionCenter(probes: probes, settings: store, defaults: defaults)
    }

    @Test func refreshMapsReadings() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        await c.refresh()
        #expect(c.item(.microphone)?.status == .notAsked)
        #expect(c.missingRequired.map(\.kind) == [.microphone, .systemAudio])
    }

    @Test func requestAsksTheSystemThenRefreshes() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        await c.perform(.request, on: .microphone)
        #expect(probes.requested == ["mic"])
        #expect(c.item(.microphone)?.status == .allowed)
    }

    /// macOS answers "denied" while its Notification Center question is still
    /// open; the row then says where to click Allow instead of only "Not allowed".
    @Test func notificationsDeniedRightAfterAskingPointsToTheBanner() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        probes.notificationsAfterRequest = .denied
        let c = center(probes)
        await c.refresh()
        #expect(c.item(.notifications)?.detail != PermissionCenter.notificationsAskedHint)
        await c.perform(.request, on: .notifications)
        #expect(c.item(.notifications)?.status == .denied)
        #expect(c.item(.notifications)?.detail == PermissionCenter.notificationsAskedHint)
        #expect(c.item(.notifications)?.actions == [.openSettings])
    }

    /// Every Allow… / Run Test / Download / Turn On button of every row reaches
    /// the matching system call. The manual UI pass never presses them (they
    /// raise system prompts), so this is where their wiring is checked.
    @Test(arguments: [SampleData.PermissionPreset.fresh, .denied, .edge])
    func everyActionButtonReachesTheSystem(_ preset: SampleData.PermissionPreset) async {
        let probes = FakeProbes(SampleData.readings(preset))
        let c = center(probes)
        await c.refresh()
        let expected = ["microphone": "mic", "systemAudio": "selfTest", "notifications": "notifications",
                        "speechRecognition": "speech", "accessibility": "accessibility", "speechModel": "download"]
        var pressed = 0
        for item in c.items {
            for action in item.actions where action != .openSettings && action != .openApp {
                let before = probes.requested.count
                let loginBefore = probes.readings.loginItem
                await c.perform(action, on: item.kind)
                pressed += 1
                let call = probes.requested.dropFirst(before).first
                if case .automation(let id) = item.kind {
                    #expect(call == "automation." + id, "\(item.id) \(action)")
                } else if item.kind == .launchAtLogin {
                    #expect(loginBefore != .enabled && probes.readings.loginItem == .enabled)
                } else {
                    #expect(call == expected[item.id], "\(item.id) \(action)")
                }
            }
        }
        #expect(pressed > 0)
    }

    @Test func selfTestIsRememberedAcrossInstances() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        await c.perform(.runTest, on: .systemAudio)
        #expect(c.item(.systemAudio)?.status == .allowed)
        #expect(!c.selfTestRunning)
        let again = center(probes)
        await again.refresh()
        #expect(again.item(.systemAudio)?.status == .allowed)
    }

    @Test func silentSelfTestNeedsCheck() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        probes.testOutcome = .silent
        let c = center(probes)
        await c.runSystemAudioTest()
        #expect(c.item(.systemAudio)?.status == .needsCheck)
    }

    @Test func downloadFailureIsShown() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        probes.downloadError = CocoaError(.fileWriteOutOfSpace)
        let c = center(probes)
        await c.perform(.download, on: .speechModel)
        guard case .failed = c.modelDownload else { Issue.record("expected failure"); return }
        #expect(c.item(.speechModel)?.status == .notDownloaded)
    }

    @Test func downloadSuccess() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        await c.downloadSpeechModel()
        #expect(c.modelDownload == .idle)
        #expect(c.item(.speechModel)?.status == .allowed)
    }

    @Test func downloadReportsProgressOnTheRow() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        probes.downloadSteps = [0.1, 0.42]
        let c = center(probes)
        await c.refresh()
        var seen: PermissionItem?
        probes.midDownload = {
            for _ in 0..<10 { await Task.yield() }
            seen = c.item(.speechModel)
        }
        await c.downloadSpeechModel()
        #expect(seen?.status == .downloading)
        #expect(seen?.progress == 0.42)
        #expect(c.item(.speechModel)?.progress == nil)
    }

    @Test func secondDownloadClickIsIgnored() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        probes.midDownload = { await c.downloadSpeechModel() }
        await c.downloadSpeechModel()
        #expect(probes.requested.filter { $0 == "download" }.count == 1)
    }

    @Test func loginItemErrorIsReportedNotHidden() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        probes.registerError = CocoaError(.featureUnsupported)
        let c = center(probes)
        c.setLaunchAtLogin(true)
        #expect(c.actionError != nil)
        #expect(store.value.launchAtLogin == false)
    }

    @Test func loginItemSuccessMirrorsSetting() async {
        let probes = FakeProbes(SampleData.readings(.fresh))
        let c = center(probes)
        await c.perform(.request, on: .launchAtLogin)
        #expect(c.item(.launchAtLogin)?.status == .allowed)
        #expect(store.value.launchAtLogin == true)
    }
}

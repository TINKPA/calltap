import AVFoundation
import AppKit
import ApplicationServices
import AudioCapture
import CallTapCore
import CoreServices
import Detection
import Foundation
import ServiceManagement
import Speech
import Summary
import Transcription
import UserNotifications

/// Reads and requests permissions. One live implementation talks to the
/// system; tests and `--snapshot` use fixed ones.
@MainActor
protocol PermissionProbing: AnyObject {
    func read(locale: Locale) async -> PermissionReadings
    func requestMicrophone() async
    func requestNotifications() async
    func requestSpeechRecognition() async
    func requestAutomation(browserID: String) async
    func promptAccessibility()
    func registerLoginItem() throws
    func unregisterLoginItem() throws
    func runSystemAudioTest() async -> SelfTestRecord.Outcome
    /// Downloads the speech model, reporting 0…1 from any thread.
    func downloadSpeechModel(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
}

/// The real system. Every read is side-effect free (no prompts); prompts
/// happen only in the `request…` calls, which the user triggers.
@MainActor
final class LivePermissionProbes: PermissionProbing {
    /// `UNUserNotificationCenter.current()` raises when the process has no bundle ID.
    private var canUseNotifications: Bool { Bundle.main.bundleIdentifier != nil }

    func read(locale: Locale) async -> PermissionReadings {
        async let notifications = notificationStatus()
        async let model = speechModel(locale: locale)
        async let intelligence = FoundationModelsSummarizer().availability()
        async let browsers = browserReadings()
        return PermissionReadings(
            microphone: AVCaptureDevice.authorizationStatus(for: .audio),
            systemAudioPreflight: SystemAudioPermission.preflight(),
            notifications: await notifications,
            speechRecognition: SFSpeechRecognizer.authorizationStatus(),
            browsers: await browsers,
            accessibilityTrusted: AXIsProcessTrusted(),
            loginItem: SMAppService.mainApp.status,
            speechModel: await model,
            appleIntelligence: await intelligence)
    }

    private func notificationStatus() async -> UNAuthorizationStatus? {
        guard canUseNotifications else { return nil }
        return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func speechModel(locale: Locale) async -> PermissionReadings.SpeechModel {
        guard let engine = await TranscriberChooser.engine(for: locale) else { return .noEngine }
        switch await engine.availability(locale: locale) {
        case .ready: return .ready
        case .needsDownload: return .needsDownload
        case .unsupported(let reason): return .unsupported(reason)
        }
    }

    /// Installed browsers with their Automation state, read without prompting.
    private func browserReadings() async -> [PermissionReadings.Browser] {
        let installed = KnownBrowser.all.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.id) != nil
        }
        var result: [PermissionReadings.Browser] = []
        for browser in installed {
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: browser.id).isEmpty
            let status: OSStatus? = browser.scriptable && running
                ? await Self.automationStatus(browser.id, ask: false) : nil
            result.append(.init(browser: browser, running: running, automation: status))
        }
        return result
    }

    /// Through `AutomationPermissionGate`: the system call can block for as
    /// long as a consent prompt is open, so it never runs on the cooperative
    /// pool, never twice at once for a browser, and a read gives up after a
    /// few seconds (`PermissionMapper.aeNoAnswer`).
    nonisolated static func automationStatus(_ bundleID: String, ask: Bool) async -> OSStatus {
        await AutomationPermissionGate.shared.status(bundleID, .any(ask: ask), timeout: ask ? 300 : 3)
            ?? AutomationPermissionGate.noAnswer
    }

    func requestMicrophone() async {
        _ = await AVCaptureDevice.requestAccess(for: .audio)
    }

    func requestNotifications() async {
        guard canUseNotifications else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    func requestSpeechRecognition() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
        }
    }

    func requestAutomation(browserID: String) async {
        _ = await Self.automationStatus(browserID, ask: true)
    }

    /// macOS shows its Accessibility alert only the first time an app asks;
    /// every later ask is silent. So the first press asks, later presses open
    /// the Accessibility pane, where the switch is.
    func promptAccessibility() {
        let asked = "io.github.tinkpa.calltap.accessibilityPrompted"
        if AXIsProcessTrusted() { return }
        if UserDefaults.standard.bool(forKey: asked) {
            Task { @MainActor in SystemSettingsPane.accessibility.open() }
            return
        }
        UserDefaults.standard.set(true, forKey: asked)
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func registerLoginItem() throws { try SMAppService.mainApp.register() }
    func unregisterLoginItem() throws { try SMAppService.mainApp.unregister() }

    func runSystemAudioTest() async -> SelfTestRecord.Outcome {
        switch await SystemAudioPermission.selfTest() {
        case .granted(let peak): .passed(peakDB: peak)
        case .silent: .silent
        case .failed(let message): .failed(message: message)
        }
    }

    func downloadSpeechModel(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let engine = await TranscriberChooser.engine(for: locale) else {
            throw NoSpeechEngine(locale: locale)
        }
        try await engine.prepare(locale: locale, progress: progress)
    }
}

/// No on-device engine can transcribe the chosen language on this macOS.
struct NoSpeechEngine: LocalizedError {
    let locale: Locale
    var errorDescription: String? {
        L("This Mac has no on-device speech engine for \(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).")
    }
}

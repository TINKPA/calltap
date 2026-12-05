import AVFoundation
import AudioCapture
import CallTapCore
import Foundation
import ServiceManagement
import Speech
import UserNotifications

/// Raw answers from the system, gathered by `PermissionProbing`. Kept apart
/// from the mapping so the mapping can be tested and snapshotted without a
/// real Mac's permission state.
struct PermissionReadings: Sendable {
    struct Browser: Sendable, Hashable {
        var browser: KnownBrowser
        var running: Bool
        /// `AEDeterminePermissionToAutomateTarget` result; nil when not asked (not scriptable).
        var automation: OSStatus?
    }

    enum SpeechModel: Sendable, Hashable {
        case ready, needsDownload
        case unsupported(String)
        /// No engine for this language on this macOS version.
        case noEngine
    }

    var microphone: AVAuthorizationStatus
    var systemAudioPreflight: SystemAudioPermission.Status
    /// nil when the process is not an app bundle and cannot ask.
    var notifications: UNAuthorizationStatus?
    var speechRecognition: SFSpeechRecognizerAuthorizationStatus
    /// Installed browsers only.
    var browsers: [Browser]
    var accessibilityTrusted: Bool
    var loginItem: SMAppService.Status
    var speechModel: SpeechModel
    var appleIntelligence: Availability
}

/// The user's choices that change what a reading means.
struct PermissionContext: Sendable, Equatable {
    var transcriptionEnabled = true
    var summaryEnabled = true
    var accessibilityHints = false
    /// Display name of the transcription language, e.g. "Chinese (China mainland)".
    var languageName = ""
    var lastSelfTest: SelfTestRecord?
    var selfTestRunning = false
    var modelDownload: ModelDownloadState = .idle
}

/// Pure mapping from readings to rows. Every branch here is a promise about
/// what the user sees, so each has a unit test.
enum PermissionMapper {
    // AppleEvents.h result codes for AEDeterminePermissionToAutomateTarget.
    static let aeNotPermitted: OSStatus = -1743
    static let aeWouldRequireConsent: OSStatus = -1744
    static let aeProcessNotFound: OSStatus = -600
    /// `AutomationPermissionGate.noAnswer` (errAETimeout): macOS did not answer in time.
    static let aeNoAnswer: OSStatus = -1712

    static func items(_ r: PermissionReadings, _ c: PermissionContext) -> [PermissionItem] {
        var list = [
            microphone(r.microphone),
            systemAudio(preflight: r.systemAudioPreflight, lastTest: c.lastSelfTest, running: c.selfTestRunning),
            notifications(r.notifications),
            launchAtLogin(r.loginItem),
            speechModel(r.speechModel, c),
            speechRecognition(r.speechRecognition),
            appleIntelligence(r.appleIntelligence, summaryEnabled: c.summaryEnabled),
        ]
        list += r.browsers.map(automation)
        list.append(accessibility(trusted: r.accessibilityTrusted, hintsOn: c.accessibilityHints))
        return list
    }

    static func microphone(_ s: AVAuthorizationStatus) -> PermissionItem {
        var item = PermissionItem(kind: .microphone, title: L("Microphone"),
                                  reason: L("Records your side of the call."),
                                  symbol: "mic.fill", requirement: .required, status: .unknown,
                                  actions: [], settingsPane: .microphone)
        switch s {
        case .authorized: item.status = .allowed
        case .notDetermined: item.status = .notAsked; item.actions = [.request]
        case .denied:
            item.status = .denied; item.actions = [.openSettings]
            item.detail = L("Turn on CallTap in System Settings, then come back.")
        case .restricted:
            item.status = .denied
            item.detail = L("Blocked by a device management profile on this Mac.")
        @unknown default: item.status = .unknown
        }
        return item
    }

    static func systemAudio(preflight: SystemAudioPermission.Status, lastTest: SelfTestRecord?,
                            running: Bool) -> PermissionItem {
        var item = PermissionItem(kind: .systemAudio, title: L("System Audio Recording"),
                                  reason: L("Records the other side from the call app's sound. When macOS does not say whether it is allowed, Run Test checks by recording a short quiet tone."),
                                  symbol: "speaker.wave.2.fill", requirement: .required, status: .unknown,
                                  actions: [.runTest], settingsPane: .systemAudio)
        if let lastTest { item.detail = describe(lastTest) }
        if running {
            item.status = .unknown
            item.statusLabel = L("Testing…")
            item.actions = []
            return item
        }
        switch preflight {
        case .granted: item.status = .allowed
        case .denied: item.status = .denied; item.actions = [.openSettings, .runTest]
        case .notDetermined:
            // macOS can keep answering "not asked" after capture already works;
            // a passed test is the stronger evidence.
            if case .passed = lastTest?.outcome {
                item.status = .allowed
            } else {
                item.status = .notAsked; item.actions = [.request]
            }
        case .unknown:
            switch lastTest?.outcome {
            case .passed: item.status = .allowed
            case .silent:
                item.status = .needsCheck
                item.actions = [.openSettings, .runTest]
            case .failed, nil:
                item.status = .unknown
                item.statusLabel = L("Unknown — Run Test")
            }
        }
        return item
    }

    static func describe(_ record: SelfTestRecord) -> String {
        let when = record.date.formatted(date: .abbreviated, time: .shortened)
        switch record.outcome {
        case .passed: return L("Last test passed, \(when).")
        case .silent:
            return L("Last test heard only silence (\(when)). Turn on CallTap under System Audio Recording Only, then run the test again.")
        case .failed(let message): return L("Last test could not run (\(when)): \(message)")
        }
    }

    static func notifications(_ s: UNAuthorizationStatus?) -> PermissionItem {
        var item = PermissionItem(kind: .notifications, title: L("Notifications"),
                                  reason: L("Tells you when a transcript is ready or a recording needs attention."),
                                  symbol: "bell.badge.fill", requirement: .recommended, status: .unknown,
                                  actions: [], settingsPane: .notifications)
        switch s {
        case nil:
            item.status = .unavailable
            item.detail = L("Available when CallTap runs from its app bundle.")
            item.settingsPane = nil
        case .authorized?, .provisional?, .ephemeral?: item.status = .allowed
        case .denied?: item.status = .denied; item.actions = [.openSettings]
        case .notDetermined?: item.status = .notAsked; item.actions = [.request]
        @unknown default: item.status = .unknown
        }
        return item
    }

    static func speechRecognition(_ s: SFSpeechRecognizerAuthorizationStatus) -> PermissionItem {
        var item = PermissionItem(kind: .speechRecognition, title: L("Speech Recognition"),
                                  reason: L("Only needed if transcription asks for it. On-device transcription normally runs without it."),
                                  symbol: "quote.bubble.fill", requirement: .optional, status: .unknown,
                                  actions: [], settingsPane: .speechRecognition)
        switch s {
        case .authorized: item.status = .allowed
        case .denied: item.status = .denied; item.actions = [.openSettings]
        case .restricted:
            item.status = .denied
            item.detail = L("Blocked by a device management profile on this Mac.")
        case .notDetermined: item.status = .notAsked; item.actions = [.request]
        @unknown default: item.status = .unknown
        }
        return item
    }

    static func automation(_ b: PermissionReadings.Browser) -> PermissionItem {
        var item = PermissionItem(kind: .automation(browserID: b.browser.id),
                                  title: L("Automation: \(b.browser.name)"),
                                  reason: L("Reads tab addresses in \(b.browser.name) to tell a meeting from a video."),
                                  iconBundleID: b.browser.id, requirement: .optional, status: .unknown,
                                  actions: [], settingsPane: .automation)
        guard b.browser.scriptable else {
            item.status = .unavailable
            item.statusLabel = L("Not scriptable")
            item.reason = L("\(b.browser.name) has no tab list for other apps. Better browser detection (Accessibility) covers it instead.")
            item.settingsPane = nil
            return item
        }
        switch b.automation {
        case 0?: item.status = .allowed
        case aeNotPermitted?: item.status = .denied; item.actions = [.openSettings]
        case aeWouldRequireConsent?: item.status = .notAsked; item.actions = [.request]
        case _ where !b.running, aeProcessNotFound?:
            item.status = .unknown
            item.detail = L("Open \(b.browser.name) so CallTap can read this permission.")
            item.actions = [.openApp]
        case aeNoAnswer?:
            // A consent prompt for this browser is usually open somewhere
            // (possibly behind other windows); macOS answers once it is closed.
            item.status = .unknown
            item.statusLabel = L("Waiting")
            item.detail = L("macOS has not answered yet. A permission prompt for \(b.browser.name) may be open behind other windows: answer it, and this updates.")
            item.actions = [.openSettings]
        case let code?:
            item.status = .unknown
            item.detail = L("macOS returned error \(String(code)).")
        case nil:
            item.status = .unknown
        }
        return item
    }

    static func accessibility(trusted: Bool, hintsOn: Bool) -> PermissionItem {
        var item = PermissionItem(kind: .accessibility, title: L("Accessibility"),
                                  reason: L("Reads browser window titles for Better browser detection, including Firefox. Only used if you turn that on."),
                                  symbol: "accessibility", requirement: .optional, status: .unknown,
                                  actions: [], settingsPane: .accessibility)
        if trusted {
            item.status = .allowed
        } else if hintsOn {
            item.status = .denied
            item.actions = [.request, .openSettings]
            item.detail = L("Better browser detection is on but cannot work until CallTap is allowed.")
        } else {
            // macOS cannot tell "never asked" from "denied" here; with the
            // feature off it does not matter, so say it is off.
            item.status = .notAsked
            item.statusLabel = L("Off")
            item.actions = [.request]
        }
        return item
    }

    static func launchAtLogin(_ s: SMAppService.Status) -> PermissionItem {
        var item = PermissionItem(kind: .launchAtLogin, title: L("Launch at Login"),
                                  reason: L("Starts CallTap when you log in, so no call goes unrecorded."),
                                  symbol: "power", requirement: .recommended, status: .unknown,
                                  actions: [], settingsPane: .loginItems)
        switch s {
        case .enabled: item.status = .allowed; item.statusLabel = L("On")
        case .requiresApproval:
            item.status = .needsCheck
            item.statusLabel = L("Needs approval")
            item.detail = L("Allow CallTap in System Settings › General › Login Items.")
            item.actions = [.openSettings]
        // `mainApp` reports .notFound until it has been registered once, wherever
        // the app lives; only a failed register() means it cannot start at login.
        case .notRegistered, .notFound: item.status = .notAsked; item.statusLabel = L("Off"); item.actions = [.request]
        @unknown default: item.status = .unknown
        }
        return item
    }

    static func speechModel(_ m: PermissionReadings.SpeechModel, _ c: PermissionContext) -> PermissionItem {
        var item = PermissionItem(kind: .speechModel, title: L("Speech Model"),
                                  reason: L("Transcribes \(c.languageName) on this Mac. Apple's model is downloaded once."),
                                  symbol: "captions.bubble.fill",
                                  requirement: c.transcriptionEnabled ? .recommended : .optional,
                                  status: .unknown, actions: [])
        if case .downloading(let fraction) = c.modelDownload {
            item.status = .downloading
            item.progress = fraction
            item.detail = L("Downloading from Apple. You can close this window; the download continues.")
            return item
        }
        switch m {
        case .ready: item.status = .allowed; item.statusLabel = L("Installed")
        case .needsDownload:
            item.status = .notDownloaded
            item.actions = [.download]
            if case .failed(let message) = c.modelDownload {
                item.detail = L("Download failed: \(message)")
            } else {
                item.detail = L("Several hundred MB from Apple. Nothing is downloaded until you click Download.")
            }
        case .unsupported(let reason): item.status = .unavailable; item.detail = reason
        case .noEngine:
            item.status = .unavailable
            item.detail = L("This Mac has no on-device speech engine for \(c.languageName).")
        }
        if !c.transcriptionEnabled && item.status != .allowed {
            item.statusLabel = L("Transcription off")
        }
        return item
    }

    static func appleIntelligence(_ a: Availability, summaryEnabled: Bool) -> PermissionItem {
        var item = PermissionItem(kind: .appleIntelligence, title: L("Apple Intelligence"),
                                  reason: L("Writes summaries on this Mac with Apple's on-device model."),
                                  symbol: "sparkles", requirement: summaryEnabled ? .recommended : .optional,
                                  status: .unknown, actions: [], settingsPane: .appleIntelligence)
        switch a {
        case .ready: item.status = .allowed; item.statusLabel = L("Available")
        case .needsDownload:
            item.status = .needsCheck
            item.statusLabel = L("Model not ready")
            item.detail = L("Apple Intelligence is still preparing its model. Try again later.")
        case .unsupported(let reason):
            item.status = .unavailable
            item.detail = reason
            item.actions = [.openSettings]
        }
        return item
    }
}

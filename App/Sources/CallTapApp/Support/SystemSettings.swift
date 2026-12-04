import AppKit
import AudioCapture
import CallTapCore

/// Deep links into System Settings panes. Opening the exact pane beats a
/// "go to Privacy & Security and find…" instruction.
enum SystemSettingsPane {
    case microphone, systemAudio, notifications, speechRecognition, automation, accessibility,
         loginItems, appleIntelligence

    var url: URL {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?"
        let string: String
        switch self {
        case .microphone: string = privacy + "Privacy_Microphone"
        case .systemAudio: return SystemAudioPermission.settingsURL
        case .notifications:
            string = "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id="
                + (Bundle.main.bundleIdentifier ?? CallTapIdentity.appBundleID)
        case .speechRecognition: string = privacy + "Privacy_SpeechRecognition"
        case .automation: string = privacy + "Privacy_Automation"
        case .accessibility: string = privacy + "Privacy_Accessibility"
        case .loginItems: string = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        case .appleIntelligence: string = "x-apple.systempreferences:com.apple.Siri-Settings.extension"
        }
        return URL(string: string)!
    }

    @MainActor func open() { NSWorkspace.shared.open(url) }
}

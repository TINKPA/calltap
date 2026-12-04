import Foundation

/// Every permission or system capability CallTap depends on. The owner's top
/// requirement is that each one is visible with its real state, so this list
/// is exhaustive rather than "the ones that usually go wrong".
enum PermissionKind: Hashable, Sendable {
    case microphone
    case systemAudio
    case notifications
    case speechRecognition
    /// Apple Events to one browser, by bundle ID.
    case automation(browserID: String)
    case accessibility
    case launchAtLogin
    case speechModel
    case appleIntelligence

    /// Stable identifier for accessibility and UI tests.
    var identifier: String {
        switch self {
        case .microphone: "microphone"
        case .systemAudio: "systemAudio"
        case .notifications: "notifications"
        case .speechRecognition: "speechRecognition"
        case .automation(let id): "automation." + id
        case .accessibility: "accessibility"
        case .launchAtLogin: "launchAtLogin"
        case .speechModel: "speechModel"
        case .appleIntelligence: "appleIntelligence"
        }
    }
}

/// How much CallTap needs a permission; decides where a missing one is shown.
enum PermissionRequirement: Int, Sendable, Comparable {
    /// Recording does not work without it: shown in the menu header and onboarding.
    case required
    /// Recording works, but something users expect is missing.
    case recommended
    /// Only for a feature the user turned on.
    case optional

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// The state shown on a badge. Never guessed: when the system gives no
/// answer the state is `.unknown`, not `.allowed`.
enum PermissionStatus: Hashable, Sendable {
    case allowed
    case denied
    case notAsked
    /// We have a hint something is wrong (a silent self-test, a login item waiting for approval).
    case needsCheck
    /// The system cannot tell us; the user has to run a test or open the app.
    case unknown
    /// Not possible on this Mac (older macOS, unsupported language, not an app bundle).
    case unavailable
    /// A model that can be downloaded but is not yet.
    case notDownloaded
    case downloading
}

/// What a permission row's buttons do.
enum PermissionAction: Hashable, Sendable {
    /// Ask the system (shows its prompt) or switch the thing on.
    case request
    case openSettings
    /// System Audio self-test.
    case runTest
    /// Speech model.
    case download
    /// Launch the browser so its Automation state can be read.
    case openApp
}

/// One row of Settings › Permissions, fully resolved for display.
struct PermissionItem: Identifiable, Hashable, Sendable {
    var kind: PermissionKind
    var title: String
    var reason: String
    /// SF Symbol, or nil when `iconBundleID` gives an app icon instead.
    var symbol: String?
    var iconBundleID: String?
    var requirement: PermissionRequirement
    var status: PermissionStatus
    /// Badge text when the generic one would mislead ("Installed", "Off").
    var statusLabel: String?
    /// Extra line under the reason (last test result, what to do next).
    var detail: String?
    var actions: [PermissionAction]
    var settingsPane: SystemSettingsPane?
    /// Download progress 0…1 while `status == .downloading`; nil = not known yet.
    var progress: Double?

    var id: String { kind.identifier }

    /// Missing in a way that stops recording.
    var blocksRecording: Bool { requirement == .required && status != .allowed }
}

/// Result of the last System Audio self-test, remembered across launches,
/// because macOS has no public API to read this permission.
struct SelfTestRecord: Codable, Hashable, Sendable {
    enum Outcome: Codable, Hashable, Sendable {
        case passed(peakDB: Double)
        case silent
        case failed(message: String)
    }

    var outcome: Outcome
    var date: Date
}

/// Speech-model download state for the chosen transcription language.
enum ModelDownloadState: Equatable, Sendable {
    case idle
    /// `fraction` is nil until the system reports the download's size.
    case downloading(fraction: Double?)
    case failed(String)

    var isDownloading: Bool {
        if case .downloading = self { true } else { false }
    }
}

/// A browser CallTap can read meeting hints from (§6.2).
struct KnownBrowser: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// Has an AppleScript tab dictionary. Firefox does not; it needs Accessibility.
    let scriptable: Bool

    static let all: [KnownBrowser] = [
        KnownBrowser(id: "com.apple.Safari", name: "Safari", scriptable: true),
        KnownBrowser(id: "com.google.Chrome", name: "Google Chrome", scriptable: true),
        KnownBrowser(id: "com.microsoft.edgemac", name: "Microsoft Edge", scriptable: true),
        KnownBrowser(id: "com.brave.Browser", name: "Brave Browser", scriptable: true),
        KnownBrowser(id: "company.thebrowser.Browser", name: "Arc", scriptable: true),
        KnownBrowser(id: "org.mozilla.firefox", name: "Firefox", scriptable: false),
    ]
}

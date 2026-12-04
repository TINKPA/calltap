import CallTapCore
import Detection
import Foundation

/// Everything the user sets in Settings (§8), stored in UserDefaults as one JSON blob.
public struct CallTapSettings: Codable, Sendable, Equatable {
    public var startMode: SessionController.Mode = .ask
    public var launchAtLogin: Bool = false
    /// Bookmark-free path; the app has no sandbox.
    public var libraryPath: String = (NSHomeDirectory() as NSString).appendingPathComponent("Documents/CallTap")
    public var minKeepSeconds: Double = 20
    /// Catalog ids the user switched off ("Never for this app" adds here).
    public var deniedApps: Set<String> = []
    /// Apps the user added in Settings › Apps.
    public var userApps: [AppCatalog.Entry] = []
    public var browserAppleEventsHints: Bool = true
    public var browserAccessibilityHints: Bool = false
    public var transcriptionEnabled: Bool = true
    /// BCP-47 with region, e.g. "zh-CN", "en-US".
    public var transcriptionLocale: String = Locale.current.identifier(.bcp47)
    public var summaryEnabled: Bool = true
    public var hookPath: String? = nil
    public var automaticUpdateChecks: Bool = false
    public var onboardingCompleted: Bool = false
    public var tuning: DetectorTuning = .default

    public init() {}
}

/// Observable settings with persistence. One instance per app.
@MainActor
public final class SettingsStore: ObservableObject {
    public static let defaultsKey = CallTapIdentity.bundleIDPrefix + ".settings"

    @Published public var value: CallTapSettings {
        didSet { save() }
    }
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(CallTapSettings.self, from: data) {
            value = decoded
        } else {
            value = CallTapSettings()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

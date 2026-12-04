import CallTapCore
import Detection
import Foundation

/// Everything the user sets in Settings (§8), stored in UserDefaults as one JSON blob.
///
/// Decoding is migration-safe: a key that is missing (settings saved by an
/// older version) or unreadable (a value a newer version wrote) falls back to
/// its default on its own, so one bad key never resets the rest.
public struct CallTapSettings: Codable, Sendable, Equatable {
    public var startMode: SessionController.Mode = .ask
    public var launchAtLogin: Bool = false
    /// Bookmark-free path; the app has no sandbox. `~` is expanded when used.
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

    /// The library folder with `~` expanded.
    public var libraryURL: URL {
        URL(fileURLWithPath: (libraryPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// The permission-gated browser hint sources switched on in Settings › Browsers.
    public var hintSources: BrowserHintSources {
        BrowserHintSources(appleEvents: browserAppleEventsHints, accessibility: browserAccessibilityHints)
    }

    /// The tuning the detector runs with: `tuning` plus the General-tab minimum length.
    public var effectiveTuning: DetectorTuning {
        var t = tuning
        t.minKeepSeconds = minKeepSeconds
        return t
    }

    enum CodingKeys: String, CodingKey {
        case startMode, launchAtLogin, libraryPath, minKeepSeconds, deniedApps, userApps,
             browserAppleEventsHints, browserAccessibilityHints, transcriptionEnabled,
             transcriptionLocale, summaryEnabled, hookPath, automaticUpdateChecks,
             onboardingCompleted, tuning
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let d = CallTapSettings()
        startMode = read(.startMode, d.startMode)
        launchAtLogin = read(.launchAtLogin, d.launchAtLogin)
        libraryPath = read(.libraryPath, d.libraryPath)
        minKeepSeconds = read(.minKeepSeconds, d.minKeepSeconds)
        deniedApps = read(.deniedApps, d.deniedApps)
        userApps = read(.userApps, d.userApps)
        browserAppleEventsHints = read(.browserAppleEventsHints, d.browserAppleEventsHints)
        browserAccessibilityHints = read(.browserAccessibilityHints, d.browserAccessibilityHints)
        transcriptionEnabled = read(.transcriptionEnabled, d.transcriptionEnabled)
        transcriptionLocale = read(.transcriptionLocale, d.transcriptionLocale)
        summaryEnabled = read(.summaryEnabled, d.summaryEnabled)
        hookPath = read(.hookPath, d.hookPath)
        automaticUpdateChecks = read(.automaticUpdateChecks, d.automaticUpdateChecks)
        onboardingCompleted = read(.onboardingCompleted, d.onboardingCompleted)
        tuning = read(.tuning, d.tuning)
    }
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
        if let data = defaults.data(forKey: Self.defaultsKey) {
            do {
                value = try JSONDecoder().decode(CallTapSettings.self, from: data)
            } catch {
                Log.session.error("settings unreadable, using defaults: \(String(describing: error), privacy: .public)")
                value = CallTapSettings()
            }
        } else {
            value = CallTapSettings()
        }
    }

    private func save() {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: Self.defaultsKey)
        } catch {
            Log.session.error("settings not saved: \(String(describing: error), privacy: .public)")
        }
    }
}

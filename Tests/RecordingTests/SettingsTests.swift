import Detection
import Foundation
@testable import Recording
import Testing

@Suite struct SettingsMigrationTests {
    private func decode(_ json: String) throws -> CallTapSettings {
        try JSONDecoder().decode(CallTapSettings.self, from: Data(json.utf8))
    }

    @Test func emptyBlobGivesDefaults() throws {
        #expect(try decode("{}") == CallTapSettings())
    }

    @Test func missingKeysTakeDefaults() throws {
        // Settings written by an older version that had only a few keys.
        let s = try decode(#"{"startMode":"auto","minKeepSeconds":30,"deniedApps":["wechat"]}"#)
        var expected = CallTapSettings()
        expected.startMode = .auto
        expected.minKeepSeconds = 30
        expected.deniedApps = ["wechat"]
        #expect(s == expected)
    }

    @Test func oneUnreadableKeyDoesNotResetTheRest() throws {
        // A value a newer version wrote that this one does not know.
        let s = try decode(#"{"startMode":"sometimes","summaryEnabled":false,"hookPath":"~/bin/hook"}"#)
        #expect(s.startMode == .ask)
        #expect(s.summaryEnabled == false)
        #expect(s.hookPath == "~/bin/hook")
    }

    @Test func unknownKeysAreIgnored() throws {
        let s = try decode(#"{"futureFeature":{"x":1},"launchAtLogin":true}"#)
        #expect(s.launchAtLogin)
    }

    @Test func roundTrips() throws {
        var s = CallTapSettings()
        s.startMode = .manual
        s.transcriptionLocale = "zh-CN"
        s.tuning.idleLimit = 9
        s.hookPath = "/usr/local/bin/after-call"
        let again = try JSONDecoder().decode(CallTapSettings.self, from: JSONEncoder().encode(s))
        #expect(again == s)
    }

    @Test func effectiveTuningUsesTheGeneralMinimumLength() {
        var s = CallTapSettings()
        s.minKeepSeconds = 45
        #expect(s.effectiveTuning.minKeepSeconds == 45)
        #expect(s.effectiveTuning.idleLimit == DetectorTuning.default.idleLimit)
    }

    @Test func libraryPathExpandsTilde() {
        var s = CallTapSettings()
        s.libraryPath = "~/CallTapTestLibrary"
        #expect(s.libraryURL.path == (NSHomeDirectory() as NSString).appendingPathComponent("CallTapTestLibrary"))
    }

    @MainActor @Test func storeLoadsOldBlobsAndSavesChanges() throws {
        let defaults = UserDefaults(suiteName: "calltap-tests-\(UUID().uuidString)")!
        defaults.set(Data(#"{"startMode":"manual"}"#.utf8), forKey: SettingsStore.defaultsKey)
        let store = SettingsStore(defaults: defaults)
        #expect(store.value.startMode == .manual)
        #expect(store.value.summaryEnabled)

        store.value.summaryEnabled = false
        #expect(SettingsStore(defaults: defaults).value.summaryEnabled == false)
    }

    @MainActor @Test func corruptBlobFallsBackToDefaults() {
        let defaults = UserDefaults(suiteName: "calltap-tests-\(UUID().uuidString)")!
        defaults.set(Data("[1,2".utf8), forKey: SettingsStore.defaultsKey)
        #expect(SettingsStore(defaults: defaults).value == CallTapSettings())
    }

    @Test func processingOptionsFollowSettings() {
        var s = CallTapSettings()
        s.transcriptionLocale = "zh-CN"
        s.summaryEnabled = false
        s.hookPath = "/bin/echo"
        let o = ProcessingOptions(s)
        #expect(o.locale.identifier(.bcp47) == "zh-CN")
        #expect(!o.summaryEnabled)
        #expect(o.hookPath == "/bin/echo")
    }
}

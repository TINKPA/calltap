import Foundation
import Testing

/// App/Info.plist and its localized strings: every permission CallTap asks
/// for has a prompt text in every language, and the icon is named.
@Suite struct InfoPlistTests {
    static let appDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let usageKeys = [
        "NSMicrophoneUsageDescription", "NSAudioCaptureUsageDescription",
        "NSSpeechRecognitionUsageDescription", "NSAppleEventsUsageDescription",
    ]

    static func plist() throws -> [String: Any] {
        let data = try Data(contentsOf: appDir.appendingPathComponent("Info.plist"))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    static func strings(_ language: String) throws -> [String: String] {
        let url = appDir.appendingPathComponent("InfoPlist/\(language).lproj/InfoPlist.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    @Test func everyUsageDescriptionIsPresent() throws {
        let info = try Self.plist()
        for key in Self.usageKeys {
            let text = try #require(info[key] as? String, "\(key) missing")
            #expect(text.hasPrefix("CallTap "), "\(key) should say who is asking")
            #expect(text.hasSuffix("."))
        }
    }

    @Test func iconAndNoUpdateKeyInSource() throws {
        let info = try Self.plist()
        #expect(info["CFBundleIconFile"] as? String == "AppIcon")
        #expect(FileManager.default.fileExists(atPath: Self.appDir.appendingPathComponent("AppIcon.icns").path))
        // build-app.sh writes SUPublicEDKey only from SPARKLE_PUBLIC_ED_KEY.
        #expect(info["SUPublicEDKey"] == nil)
    }

    @Test(arguments: ["en", "zh-Hans"])
    func localizedPromptsMatch(_ language: String) throws {
        let info = try Self.plist()
        let table = try Self.strings(language)
        #expect(Set(table.keys) == Set(Self.usageKeys))
        if language == "en" {
            for key in Self.usageKeys { #expect(table[key] == info[key] as? String, "\(key) differs from Info.plist") }
        }
        #expect(table.values.allSatisfy { !$0.isEmpty })
    }
}

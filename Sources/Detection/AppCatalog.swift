import CallTapCore
import Foundation

/// Which apps count as calls, how to tap them, and which processes to ignore (§5.3).
/// Data, not code: `Resources/catalog.json` is the one place to add an app.
public struct AppCatalog: Sendable, Codable, Equatable {
    public struct Entry: Sendable, Codable, Equatable, Identifiable {
        public enum TapRule: String, Sendable, Codable {
            /// Objects whose bundle ID equals or is a dotted child of a prefix.
            case bundle
            /// Every process object whose parent PID is the browser's main PID.
            case chromiumChildren
            /// `com.apple.WebKit.GPU` objects named after Safari.
            case safariWebKitGPU
            /// Child processes of `org.mozilla.firefox` (unverified, §14).
            case firefoxChildren
        }

        public var id: String
        public var name: String
        public var kind: CallTarget.Kind
        public var bundleIDs: [String]
        /// Mic in use alone (no output) may start a recording.
        public var micAloneStarts: Bool
        public var tapRule: TapRule
        /// Checked on a real call on a real Mac.
        public var verified: Bool
        /// Shown with the app name, e.g. "Continuity calls run here".
        public var note: String?

        /// For apps the user adds in Settings › Apps.
        public init(id: String, name: String, kind: CallTarget.Kind, bundleIDs: [String], micAloneStarts: Bool,
                    tapRule: TapRule = .bundle, verified: Bool = false, note: String? = nil) {
            self.id = id
            self.name = name
            self.kind = kind
            self.bundleIDs = bundleIDs
            self.micAloneStarts = micAloneStarts
            self.tapRule = tapRule
            self.verified = verified
            self.note = note
        }

        private enum CodingKeys: String, CodingKey {
            case id, name, kind, bundleIDs, micAloneStarts, tapRule, verified, note
        }

        /// Tolerates missing optional keys, so a user app saved by an older version still loads.
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            kind = try c.decodeIfPresent(CallTarget.Kind.self, forKey: .kind) ?? .app
            bundleIDs = try c.decode([String].self, forKey: .bundleIDs)
            micAloneStarts = try c.decodeIfPresent(Bool.self, forKey: .micAloneStarts) ?? false
            tapRule = try c.decodeIfPresent(TapRule.self, forKey: .tapRule) ?? .bundle
            verified = try c.decodeIfPresent(Bool.self, forKey: .verified) ?? false
            note = try c.decodeIfPresent(String.self, forKey: .note)
        }
    }

    public var schema: Int
    public var apps: [Entry]
    /// Process name fragments (lower-cased) that never count as a call app.
    public var infra: [String]

    public init(schema: Int = 1, apps: [Entry], infra: [String]) {
        self.schema = schema
        self.apps = apps
        self.infra = infra
    }

    /// The catalog shipped in the bundle.
    public static func bundled() throws -> AppCatalog {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(AppCatalog.self, from: Data(contentsOf: url))
    }

    /// The bundled catalog plus the user's own apps, minus apps the user said "Never" to.
    public func merged(userApps: [Entry], denied: Set<String>) -> AppCatalog {
        var copy = self
        let userIDs = Set(userApps.map(\.id))
        copy.apps = (apps.filter { !userIDs.contains($0.id) } + userApps)
            .filter { !denied.contains($0.id) }
        return copy
    }

    /// The entry owning `bundleID`, by exact match or dotted prefix (`us.zoom.xos.helper`).
    public func entry(forBundleID bundleID: String) -> Entry? {
        apps.filter { entry in
            entry.bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        }.max { $0.bundleIDs.map(\.count).max() ?? 0 < $1.bundleIDs.map(\.count).max() ?? 0 }
    }

    /// Whether `process` is a system audio service that never counts as a call app.
    public func isInfra(_ process: AudioProcessInfo) -> Bool {
        let haystack = (process.bundleID + " " + process.name).lowercased()
        return infra.contains { haystack.contains($0) }
    }
}

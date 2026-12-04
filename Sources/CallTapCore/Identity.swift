/// The one place the app's identity is spelled. Everything that needs the
/// bundle ID, a defaults key or an environment-variable name derives it here.
public enum CallTapIdentity {
    public static let name = "calltap"
    public static let bundleIDPrefix = "io.github.tinkpa.calltap"
    public static let appBundleID = bundleIDPrefix
    public static let devBundleID = bundleIDPrefix + ".dev"
    public static let logSubsystem = bundleIDPrefix
    /// Environment variables passed to the post-session hook (§5.8).
    public static let envPrefix = "CALLTAP_"
}

/// A stub that a Phase 2 module has not filled in yet. Throwing this (never
/// `fatalError`) keeps the app running when an unfinished path is reached.
public struct NotImplemented: Error, CustomStringConvertible, Sendable {
    public let what: String
    public init(_ what: String) { self.what = what }
    public var description: String { "not implemented yet: \(what)" }
}

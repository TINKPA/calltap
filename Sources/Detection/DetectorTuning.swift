import Foundation

/// Every detection threshold (§6.1: "thresholds live in DetectorTuning, not in code").
/// Defaults are the prototype's values, which came from real incidents.
///
/// Stored inside the user's settings blob, so decoding tolerates missing
/// keys: a field added in a later version takes its default instead of
/// making the whole settings blob unreadable.
public struct DetectorTuning: Sendable, Codable, Equatable {
    /// Start conditions must hold this long.
    public var startConfirm: TimeInterval = 1.5
    /// Browser base rule (mic + output, no meeting hint) must hold this long.
    public var browserStartConfirm: TimeInterval = 3
    /// Stop after this long with neither output nor mic.
    public var idleLimit: TimeInterval = 6
    /// Remote peak above this counts as sound (digital silence reads -120).
    public var soundDB: Double = -80
    /// Screen Sharing guard: no remote sound for this long from the start → discard.
    public var noRemoteSeconds: TimeInterval = 90
    /// Screen Sharing guard: had sound, then silent this long → stop and keep.
    public var remoteGoneSeconds: TimeInterval = 600
    /// Sessions shorter than this go to the Trash.
    public var minKeepSeconds: TimeInterval = 20

    public init() {}
    public static let `default` = DetectorTuning()

    private enum CodingKeys: String, CodingKey {
        case startConfirm, browserStartConfirm, idleLimit, soundDB, noRemoteSeconds, remoteGoneSeconds, minKeepSeconds
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DetectorTuning.default
        startConfirm = try c.decodeIfPresent(TimeInterval.self, forKey: .startConfirm) ?? d.startConfirm
        browserStartConfirm = try c.decodeIfPresent(TimeInterval.self, forKey: .browserStartConfirm) ?? d.browserStartConfirm
        idleLimit = try c.decodeIfPresent(TimeInterval.self, forKey: .idleLimit) ?? d.idleLimit
        soundDB = try c.decodeIfPresent(Double.self, forKey: .soundDB) ?? d.soundDB
        noRemoteSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .noRemoteSeconds) ?? d.noRemoteSeconds
        remoteGoneSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .remoteGoneSeconds) ?? d.remoteGoneSeconds
        minKeepSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .minKeepSeconds) ?? d.minKeepSeconds
    }
}

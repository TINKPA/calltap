import CallTapCore
import CoreAudio
import Foundation

/// One running instance of a catalogued app together with every audio
/// process object that belongs to it under its `TapRule` (§5.3).
///
/// A call app's audio rarely lives in one process: Zoom has `caphost`,
/// Chromium plays and captures in an AudioService helper whose only link to
/// the browser is its parent PID, and Safari's audio runs in a shared
/// `com.apple.WebKit.GPU` service attributed by its localized name. The
/// detector reasons about families, never single processes.
struct AppFamily: Sendable, Equatable {
    /// Distinguishes several instances of one browser; single-instance apps use `pid == 0`.
    struct Key: Sendable, Hashable {
        let catalogID: String
        let pid: pid_t
    }

    let entry: AppCatalog.Entry
    /// The app's main process (the browser's main PID for browsers).
    let mainPID: pid_t
    /// The main process's bundle ID, or the entry's first bundle ID when the main process has no audio object.
    let mainBundleID: String
    let members: [AudioProcessInfo]

    var key: Key { Key(catalogID: entry.id, pid: entry.tapRule == .bundle ? 0 : mainPID) }
    var pids: Set<pid_t> { Set(members.map(\.pid)).union([mainPID]) }
    var isUsingMic: Bool { members.contains { $0.isUsingMic } }
    var isOutputting: Bool { members.contains { $0.isOutputting } }
    var isActive: Bool { isUsingMic || isOutputting }

    func target(appName: String? = nil) -> CallTarget {
        CallTarget(catalogID: entry.id, appName: appName ?? entry.name, bundleID: mainBundleID,
                   kind: entry.kind, pid: mainPID, objectIDs: members.map(\.objectID).sorted())
    }
}

extension AppCatalog {
    /// Bundle ID of the Phone app; when it has an audio object, an `avconferenced` call is labelled "Phone" (§5.3).
    static let phoneBundleID = "com.apple.mobilephone"
    /// The shared WebKit audio/video service Safari's audio runs in (§6.2).
    static let webKitGPUBundleID = "com.apple.WebKit.GPU"

    /// Every catalogued app that has at least one audio object right now.
    /// Infra processes and `excludedPIDs` (calltap itself) never become members.
    func families(in processes: [AudioProcessInfo], excluding excludedPIDs: Set<pid_t> = []) -> [AppFamily] {
        let eligible = processes.filter { !excludedPIDs.contains($0.pid) && !isInfra($0) }
        return apps.flatMap { Self.families(of: $0, in: eligible) }
    }

    /// The family a recording's target belongs to: same instance if it still
    /// exists, otherwise any instance of the same app (it restarted mid-call).
    /// Targets started by hand for an app not in the catalog resolve by bundle ID or PID.
    func family(for target: CallTarget, in processes: [AudioProcessInfo],
                excluding excludedPIDs: Set<pid_t> = []) -> AppFamily? {
        let eligible = processes.filter { !excludedPIDs.contains($0.pid) && !isInfra($0) }
        let entry = apps.first { $0.id == target.catalogID } ?? Self.adHocEntry(for: target)
        let candidates: [AppFamily]
        if entry.bundleIDs.isEmpty {
            let members = eligible.filter { $0.pid == target.pid }
            candidates = members.isEmpty ? [] : [AppFamily(entry: entry, mainPID: target.pid,
                                                           mainBundleID: target.bundleID, members: members)]
        } else {
            candidates = Self.families(of: entry, in: eligible)
        }
        return candidates.first { $0.mainPID == target.pid }
            ?? candidates.first { $0.isActive }
            ?? candidates.first
    }

    /// Audio objects to tap for `target` in the current process list: the
    /// body of `TapTargets.resolve` for recordings, so a rebuild after an app
    /// restart or a new browser helper picks up the new objects (§5.2).
    public func objectIDs(for target: CallTarget, in processes: [AudioProcessInfo]) -> [AudioObjectID] {
        family(for: target, in: processes)?.target().objectIDs ?? []
    }

    /// One target per running catalogued app that has audio objects, for the
    /// menu's "Record…" list. Includes idle apps: the user decides.
    public func recordableTargets(in processes: [AudioProcessInfo]) -> [CallTarget] {
        families(in: processes).map { $0.target(appName: displayName(for: $0, in: processes)) }
    }

    /// "Phone" for `avconferenced` while the Phone app is around, else the catalog name.
    func displayName(for family: AppFamily, in processes: [AudioProcessInfo]) -> String {
        let isConference = family.entry.bundleIDs.contains(Self.conferenceBundleID)
        if isConference, processes.contains(where: { $0.bundleID == Self.phoneBundleID }) {
            return "Phone"
        }
        return family.entry.name
    }

    // MARK: - Tap rules

    private static func families(of entry: Entry, in processes: [AudioProcessInfo]) -> [AppFamily] {
        switch entry.tapRule {
        case .bundle: bundleFamily(entry, processes).map { [$0] } ?? []
        case .chromiumChildren, .firefoxChildren: childFamilies(entry, processes)
        case .safariWebKitGPU: safariFamily(entry, processes).map { [$0] } ?? []
        }
    }

    /// Objects whose bundle ID equals or is a dotted child of one of the entry's IDs.
    private static func bundleFamily(_ entry: Entry, _ processes: [AudioProcessInfo]) -> AppFamily? {
        let members = processes.filter { matches($0.bundleID, entry.bundleIDs) }
        guard !members.isEmpty else { return nil }
        let main = entry.bundleIDs.lazy.compactMap { id in
            members.filter { $0.bundleID.caseInsensitiveCompare(id) == .orderedSame }.min { $0.pid < $1.pid }
        }.first ?? members.min { $0.pid < $1.pid }!
        return AppFamily(entry: entry, mainPID: main.pid, mainBundleID: main.bundleID, members: members)
    }

    /// One family per browser instance: the main process plus every object whose
    /// parent PID is that main process. Helpers (`<bundle>.helper`) whose main
    /// process has no audio object of its own (a headless instance) are grouped
    /// by their parent PID, so several instances never merge.
    private static func childFamilies(_ entry: Entry, _ processes: [AudioProcessInfo]) -> [AppFamily] {
        let mains = processes.filter { p in
            entry.bundleIDs.contains { p.bundleID.caseInsensitiveCompare($0) == .orderedSame }
        }
        var mainPIDs = Set(mains.map(\.pid))
        for p in processes where matches(p.bundleID, entry.bundleIDs) && !mainPIDs.contains(p.pid) && p.parentPID > 1 {
            mainPIDs.insert(p.parentPID)
        }
        return mainPIDs.sorted().compactMap { mainPID in
            let members = processes.filter { $0.pid == mainPID || $0.parentPID == mainPID }
            guard !members.isEmpty else { return nil }
            let bundleID = mains.first { $0.pid == mainPID }?.bundleID ?? entry.bundleIDs[0]
            return AppFamily(entry: entry, mainPID: mainPID, mainBundleID: bundleID, members: members)
        }
    }

    /// Safari's own process (if it has an audio object) plus the WebKit GPU
    /// services named after it ("Safari Graphics and Media"). The GPU
    /// service's parent is launchd, so the localized name is the only public link.
    private static func safariFamily(_ entry: Entry, _ processes: [AudioProcessInfo]) -> AppFamily? {
        let main = processes.first { p in
            entry.bundleIDs.contains { p.bundleID.caseInsensitiveCompare($0) == .orderedSame }
        }
        let prefix = (main?.name).flatMap { $0.isEmpty ? nil : $0 } ?? entry.name
        let gpus = processes.filter {
            matches($0.bundleID, [webKitGPUBundleID]) && $0.name.hasPrefix(prefix)
        }
        let members = (main.map { [$0] } ?? []) + gpus
        guard let anchor = main ?? gpus.first else { return nil }
        return AppFamily(entry: entry, mainPID: anchor.pid, mainBundleID: main?.bundleID ?? entry.bundleIDs[0],
                         members: members)
    }

    /// Case-insensitive "equal or dotted child": Arc's helper is
    /// `company.thebrowser.browser.helper` under `company.thebrowser.Browser`.
    static func matches(_ bundleID: String, _ ids: [String]) -> Bool {
        guard !bundleID.isEmpty else { return false }
        let lower = bundleID.lowercased()
        return ids.contains { id in
            let base = id.lowercased()
            return lower == base || lower.hasPrefix(base + ".")
        }
    }

    private static func adHocEntry(for target: CallTarget) -> Entry {
        Entry(id: target.catalogID, name: target.appName, kind: target.kind,
              bundleIDs: target.bundleID.isEmpty ? [] : [target.bundleID],
              micAloneStarts: true, tapRule: .bundle, verified: false, note: nil)
    }
}

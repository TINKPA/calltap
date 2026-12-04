import CallTapCore
import CoreAudio
import Detection
import Foundation

/// Applies a catalog entry's tap rule (§5.3 table) to a process list: which
/// audio objects belong to the app, and which PID is its main process.
///
/// Used to fill the "Record…" menu, to build `CallTarget`s for manual starts,
/// and as the `TapTargets.resolve` closure that re-reads object IDs when the
/// remote track rebuilds (apps restart audio helpers mid-call).
public enum TapTargetResolver {
    /// WebKit's GPU process, which plays and captures Safari's audio.
    static let webKitGPUBundleID = "com.apple.WebKit.GPU"

    /// Processes covered by `entry`'s tap rule. `mainPID` pins a browser's
    /// main process when it is already known (from an earlier `CallTarget`).
    public static func members(of entry: AppCatalog.Entry, mainPID: pid_t? = nil,
                               in processes: [AudioProcessInfo]) -> [AudioProcessInfo] {
        let owned = processes.filter { owns(entry, $0.bundleID) }
        switch entry.tapRule {
        case .bundle:
            return owned
        case .chromiumChildren, .firefoxChildren:
            guard let main = mainPID ?? self.mainPID(of: entry, in: processes) else { return owned }
            return processes.filter { $0.pid == main || $0.parentPID == main || owns(entry, $0.bundleID) }
        case .safariWebKitGPU:
            return owned + processes.filter {
                $0.bundleID == webKitGPUBundleID && !entry.name.isEmpty && $0.name.hasPrefix(entry.name)
            }
        }
    }

    /// The app's main PID: the process whose bundle ID is exactly the entry's,
    /// else the parent of its helpers (Chromium), else the first member.
    public static func mainPID(of entry: AppCatalog.Entry, in processes: [AudioProcessInfo]) -> pid_t? {
        if let exact = processes.first(where: { entry.bundleIDs.contains($0.bundleID) }) {
            return exact.pid
        }
        let helpers = processes.filter { owns(entry, $0.bundleID) }
        switch entry.tapRule {
        case .chromiumChildren, .firefoxChildren:
            return helpers.first(where: { $0.parentPID > 1 })?.parentPID ?? helpers.first?.pid
        case .bundle:
            return helpers.first?.pid
        case .safariWebKitGPU:
            return helpers.first?.pid
                ?? processes.first { $0.bundleID == webKitGPUBundleID && $0.name.hasPrefix(entry.name) }?.pid
        }
    }

    /// One target per catalog app that is outputting or using the mic in `snapshot`.
    public static func activeTargets(in snapshot: AudioSnapshot, catalog: AppCatalog) -> [CallTarget] {
        let processes = snapshot.processes.filter { $0.pid != getpid() }
        return catalog.apps.compactMap { entry in
            let members = members(of: entry, in: processes)
            guard members.contains(where: { $0.isUsingMic || $0.isOutputting }) else { return nil }
            return target(for: entry, members: members, in: processes)
        }
    }

    /// A `CallTarget` for `entry` built from whatever of it is in `processes`, or nil when none is.
    public static func target(for entry: AppCatalog.Entry, in processes: [AudioProcessInfo]) -> CallTarget? {
        let members = members(of: entry, in: processes)
        return members.isEmpty ? nil : target(for: entry, members: members, in: processes)
    }

    private static func target(for entry: AppCatalog.Entry, members: [AudioProcessInfo],
                               in processes: [AudioProcessInfo]) -> CallTarget {
        CallTarget(catalogID: entry.id, appName: entry.name, bundleID: entry.bundleIDs.first ?? "",
                   kind: entry.kind, pid: mainPID(of: entry, in: processes) ?? members[0].pid,
                   objectIDs: members.map(\.objectID))
    }

    /// Exact bundle ID or a dotted child of it (`us.zoom.xos.helper`), like `AppCatalog.entry(forBundleID:)`.
    private static func owns(_ entry: AppCatalog.Entry, _ bundleID: String) -> Bool {
        !bundleID.isEmpty && entry.bundleIDs.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
    }
}

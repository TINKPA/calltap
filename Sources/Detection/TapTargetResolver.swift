import CallTapCore
import CoreAudio
import Foundation

/// Applies a catalog entry's tap rule (§5.3 table) to a process list: which
/// audio objects belong to the app, and which PID is its main process.
///
/// A thin public face over `AppCatalog`'s app families, so detection, the
/// "Record…" menu, manual starts, the CLI and the remote track's rebuilds
/// all group processes the same way.
public enum TapTargetResolver {
    /// Processes covered by `entry`'s tap rule: one instance of the app (the
    /// one whose main process is `mainPID` when given, else the first active
    /// one). Infra processes never count.
    public static func members(of entry: AppCatalog.Entry, mainPID: pid_t? = nil,
                               in processes: [AudioProcessInfo]) -> [AudioProcessInfo] {
        family(of: entry, mainPID: mainPID, in: processes)?.members ?? []
    }

    /// The app's main PID: the process whose bundle ID is exactly the entry's,
    /// else the parent of its helpers (Chromium), else the first member.
    public static func mainPID(of entry: AppCatalog.Entry, in processes: [AudioProcessInfo]) -> pid_t? {
        family(of: entry, in: processes)?.mainPID
    }

    /// A `CallTarget` for `entry` built from whatever of it is in `processes`, or nil when none is.
    public static func target(for entry: AppCatalog.Entry, in processes: [AudioProcessInfo]) -> CallTarget? {
        family(of: entry, in: processes)?.target()
    }

    /// One target per catalog app instance that is outputting or using the
    /// mic in `snapshot`; calltap's own process never counts.
    public static func activeTargets(in snapshot: AudioSnapshot, catalog: AppCatalog,
                                     excluding excludedPIDs: Set<pid_t> = [getpid()]) -> [CallTarget] {
        catalog.families(in: snapshot.processes, excluding: excludedPIDs)
            .filter(\.isActive)
            .map { $0.target(appName: catalog.displayName(for: $0, in: snapshot.processes)) }
    }

    /// The objects to tap for `target` now: the body of `TapTargets.resolve`.
    /// Re-reads the live process list (cheap: no browser hints), and falls
    /// back to `target.objectIDs` when the app has no audio object right now,
    /// so a rebuild never ends up tapping nothing.
    public static func currentObjectIDs(for target: CallTarget, catalog: AppCatalog,
                                        processes: () throws -> [AudioProcessInfo] = AudioProcessMonitor.currentProcesses)
        -> [AudioObjectID] {
        guard let list = try? processes() else { return target.objectIDs }
        let ids = catalog.objectIDs(for: target, in: list.filter { $0.pid != getpid() })
        return ids.isEmpty ? target.objectIDs : ids
    }

    private static func family(of entry: AppCatalog.Entry, mainPID: pid_t? = nil,
                               in processes: [AudioProcessInfo]) -> AppFamily? {
        let candidates = AppCatalog.families(of: entry, in: processes)
        if let mainPID, let pinned = candidates.first(where: { $0.mainPID == mainPID }) { return pinned }
        return candidates.first(where: \.isActive) ?? candidates.first
    }
}

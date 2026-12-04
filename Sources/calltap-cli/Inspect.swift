import CallTapCore
import Detection
import Foundation
import Recording

// Read-only commands: list, assertions, catalog.

func listProcesses() throws {
    let snapshot = try AudioProcessMonitor().snapshotNow()
    let catalog = try AppCatalog.bundled()
    print(pad("PID", 8) + pad("PPID", 8) + pad("MIC", 5) + pad("OUT", 5) + pad("APP", 16) + "BUNDLE / NAME")
    for p in snapshot.processes.sorted(by: { $0.pid < $1.pid }) {
        let app = catalog.entry(forBundleID: p.bundleID)?.id ?? (catalog.isInfra(p) ? "(infra)" : "-")
        let label = [p.bundleID, p.name].filter { !$0.isEmpty }.joined(separator: "  ")
        print(pad("\(p.pid)", 8) + pad("\(p.parentPID)", 8) + pad(p.isUsingMic ? "yes" : "-", 5)
              + pad(p.isOutputting ? "yes" : "-", 5) + pad(app, 16) + label)
    }
    let active = TapTargetResolver.activeTargets(in: snapshot, catalog: catalog)
    print("\n\(snapshot.processes.count) audio processes; recordable now: "
          + (active.isEmpty ? "none" : active.map(\.appName).joined(separator: ", ")))
    if snapshot.screenSharingActive { print("Screen Sharing is active.") }
}

func listAssertions() throws {
    let snapshot = try AudioProcessMonitor().snapshotNow()
    let names = Dictionary(snapshot.processes.map { ($0.pid, $0.bundleID.isEmpty ? $0.name : $0.bundleID) },
                           uniquingKeysWith: { a, _ in a })
    guard !snapshot.powerAssertions.isEmpty else { return print("no power assertions") }
    for (pid, assertions) in snapshot.powerAssertions.sorted(by: { $0.key < $1.key }) {
        let hint = MeetingHints.fromPowerAssertions(assertions).map { "  → \($0)" } ?? ""
        print("\(pid) \(names[pid] ?? "")\(hint)")
        for a in assertions { print("    #\(a.id) \(a.type): \(a.name)") }
    }
}

func printCatalog() throws {
    let catalog = try AppCatalog.bundled()
    print(pad("ID", 17) + pad("KIND", 9) + pad("MIC ALONE", 10) + pad("TAP RULE", 17) + "BUNDLE IDS")
    for app in catalog.apps {
        print(pad(app.id, 17) + pad(app.kind.rawValue, 9) + pad(app.micAloneStarts ? "yes" : "-", 10)
              + pad(app.tapRule.rawValue, 17) + app.bundleIDs.joined(separator: ", ")
              + (app.verified ? "" : "  (unverified)"))
    }
    print("\ninfra: " + catalog.infra.joined(separator: ", "))
}

import CallTapCore
import Detection
import Foundation

/// `calltap detect --replay <jsonl>`: runs `CallDetector` over a recorded
/// detection trace (the app's "Save detection trace", or a fixture) and prints
/// its actions. Level readings in the trace are fed in as the app feeds them,
/// and starts and stops are fed back as the recording state, so stop rules fire too.
func replay(_ args: Arguments) throws {
    var args = args
    guard let path = try args.option("--replay") else { throw CLIError("usage: calltap detect --replay <file.jsonl>") }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let entries: [TraceEntry]
    do { entries = try DetectionTrace.read(url) } catch let error as DetectionTrace.LineError {
        throw CLIError("\(path):\(error.line): not a detection trace line (\(error.reason))")
    } catch {
        throw CLIError("cannot read \(path): \(error.localizedDescription)")
    }
    let events = DetectionTrace.replay(entries, catalog: try AppCatalog.bundled())
    for event in events { print(event.description) }
    let levels = entries.reduce(0) { $0 + $1.levels.count }
    print("# \(entries.count) snapshots, \(levels) level readings, \(events.count) actions")
}

import CallTapCore
import Detection
import Foundation

/// `calltap detect --replay <jsonl>`: runs `CallDetector` over recorded
/// snapshots and prints its actions. Starts and stops are fed back as the
/// recording state, as the app does, so stop rules fire too.
func replay(_ args: Arguments) throws {
    var args = args
    guard let path = try args.option("--replay") else { throw CLIError("usage: calltap detect --replay <file.jsonl>") }
    let text: String
    do { text = try String(contentsOfFile: path, encoding: .utf8) } catch {
        throw CLIError("cannot read \(path): \(error.localizedDescription)")
    }
    var detector = CallDetector(catalog: try AppCatalog.bundled())
    var recording: RecordingState?
    let decoder = JSONDecoder()
    for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
    where !line.trimmingCharacters(in: .whitespaces).isEmpty {
        let snapshot: AudioSnapshot
        do { snapshot = try decoder.decode(AudioSnapshot.self, from: Data(line.utf8)) } catch {
            throw CLIError("\(path):\(n + 1): not an AudioSnapshot (\(error.localizedDescription))")
        }
        for action in detector.step(snapshot, recording: recording) {
            print(String(format: "%9.1f  ", snapshot.time) + describe(action))
            switch action {
            case .startRecording(let target, _):
                recording = RecordingState(target: target, startedAt: snapshot.time)
            case .stopRecording, .discardRecording:
                recording = nil
            case .suppress, .unsuppress, .warnNoPermission:
                break
            }
        }
    }
}

private func describe(_ action: DetectorAction) -> String {
    switch action {
    case .startRecording(let t, let trigger):
        "start    \(t.appName) [\(t.catalogID)] pid \(t.pid) trigger=\(trigger) objects=\(t.objectIDs)"
    case .stopRecording(let reason): "stop     \(reason.rawValue)"
    case .discardRecording(let reason): "discard  \(reason.rawValue)"
    case .suppress(let bundleID): "suppress \(bundleID)"
    case .unsuppress(let bundleID): "unsuppress \(bundleID)"
    case .warnNoPermission: "warn     system audio permission looks denied"
    }
}

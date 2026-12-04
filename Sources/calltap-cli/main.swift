import AudioCapture
import CallTapCore
import Detection
import Foundation
import Library

// Debug tool shipped inside the app bundle (§4):
//   calltap list
//   calltap record <app|pid>
//   calltap detect --replay <file.jsonl>
//   calltap assertions
//   calltap catalog

let usage = """
usage: calltap <command>
  list                      audio processes right now (mic / output)
  record <app|pid>          record one app's audio and the mic until Ctrl-C
  detect --replay <jsonl>   run the detector over recorded snapshots
  assertions                power assertions per process (browser meeting hints)
  catalog                   print the bundled app catalog
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var args = CommandLine.arguments.dropFirst()
guard let command = args.popFirst() else { fail(usage) }

do {
    switch command {
    case "catalog":
        let catalog = try AppCatalog.bundled()
        for app in catalog.apps {
            print("\(app.id.padding(toLength: 16, withPad: " ", startingAt: 0)) \(app.kind.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0)) \(app.bundleIDs.joined(separator: ", "))")
        }
    case "list":
        let snapshot = try AudioProcessMonitor().snapshotNow()
        for p in snapshot.processes {
            print("\(p.pid)\t\(p.isUsingMic ? "mic" : "-")\t\(p.isOutputting ? "out" : "-")\t\(p.bundleID)")
        }
    case "detect":
        guard args.popFirst() == "--replay", let path = args.popFirst() else { fail(usage) }
        var detector = CallDetector(catalog: try AppCatalog.bundled())
        let text = try String(contentsOfFile: path, encoding: .utf8)
        for line in text.split(separator: "\n") where !line.isEmpty {
            let snapshot = try JSONDecoder().decode(AudioSnapshot.self, from: Data(line.utf8))
            for action in detector.step(snapshot, recording: nil) {
                print(String(format: "%9.1f  ", snapshot.time) + "\(action)")
            }
        }
    case "record", "assertions":
        throw NotImplemented("calltap \(command)")
    case "-h", "--help", "help":
        print(usage)
    default:
        fail(usage)
    }
} catch {
    fail("calltap: \(error)")
}

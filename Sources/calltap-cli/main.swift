import Foundation

// Debug tool shipped inside the app bundle (§4). Every command prints plain
// text meant for a terminal or a bug report.

let usage = """
usage: calltap <command>
  list                          audio processes right now (mic / output, catalog app)
  record <app|pid> [--out DIR]  record one app's audio and the mic until Ctrl-C
  detect --replay <jsonl>       run the detector over recorded snapshots
  assertions                    power assertions per process (browser meeting hints)
  catalog                       print the bundled app catalog
  transcribe <file> [--locale ID]
                                transcribe one audio file on-device (e.g. --locale en-US)
  version                       print the version
"""

do {
    var args = Arguments(CommandLine.arguments.dropFirst())
    guard let command = args.next() else { throw CLIError(usage) }
    switch command {
    case "list": try listProcesses()
    case "record": try await record(query: args.required("an app name or pid"), out: args.option("--out"))
    case "detect": try replay(args)
    case "assertions": try listAssertions()
    case "catalog": try printCatalog()
    case "transcribe":
        try await transcribe(file: args.required("an audio file"), locale: args.option("--locale"))
    case "version", "--version": print("calltap \(cliVersion())")
    case "help", "-h", "--help": print(usage)
    default: throw CLIError("unknown command \"\(command)\"\n\n\(usage)")
    }
} catch let error as CLIError {
    fail(error.message)
} catch {
    fail("calltap: \(error)")
}

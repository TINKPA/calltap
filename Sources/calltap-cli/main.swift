import Foundation
import Recording

// Debug tool shipped inside the app bundle (§4). Every command prints plain
// text meant for a terminal or a bug report.

let usage = """
usage: calltap <command>
  list                          audio processes right now (mic / output, catalog app)
  record <app|pid> [--out DIR | --library DIR] [--seconds N] [--no-mic]
                                record one app's audio and the mic until Ctrl-C; with
                                --library, as a session the app and `process` can use
  process <session-dir> [--locale ID] [--hook PATH] [--no-transcript] [--no-summary]
                                run compress, transcribe, summarize and the hook now
  detect --replay <jsonl>       run the detector over a saved detection trace
  import <folder> [--dry-run]   turn prototype recordings into library sessions in place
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
    // Options are taken out before the positional argument, so an option's
    // value (`--out DIR`, `--seconds 4`) is never read as the app or folder.
    case "record":
        let seconds = try args.option("--seconds").map { value in
            guard let s = Double(value), s > 0 else { throw CLIError("--seconds needs a positive number") }
            return s
        }
        let options = RecordOptions(out: try args.option("--out"), library: try args.option("--library"),
                                    seconds: seconds, microphone: !args.flag("--no-mic"))
        guard options.out == nil || options.library == nil else { throw CLIError("use --out or --library, not both") }
        let query = try args.required("an app name or pid")
        try args.checkEmpty()
        try await record(query: query, options: options)
    case "process":
        let locale = try args.option("--locale").map(Locale.init(identifier:)) ?? .current
        let options = ProcessingOptions(transcriptionEnabled: !args.flag("--no-transcript"), locale: locale,
                                        summaryEnabled: !args.flag("--no-summary"), hookPath: try args.option("--hook"))
        let dir = try args.required("a session folder")
        try args.checkEmpty()
        try await process(sessionDir: dir, options: options)
    case "detect": try replay(args)
    case "import":
        let folder = try args.required("a folder of prototype recordings")
        let dryRun = args.flag("--dry-run")
        try args.checkEmpty()
        try await importLegacy(folder: folder, dryRun: dryRun)
    case "assertions": try listAssertions()
    case "catalog": try printCatalog()
    case "transcribe":
        let locale = try args.option("--locale")
        let file = try args.required("an audio file")
        try args.checkEmpty()
        try await transcribe(file: file, locale: locale)
    case "version", "--version": print("calltap \(cliVersion())")
    case "help", "-h", "--help": print(usage)
    default: throw CLIError("unknown command \"\(command)\"\n\n\(usage)")
    }
} catch let error as CLIError {
    fail(error.message)
} catch {
    fail("calltap: \(error)")
}

import Foundation

/// An error whose message is shown to the user as is.
struct CLIError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Positional arguments and `--name value` options, read in order.
struct Arguments {
    private var rest: [String]

    init(_ args: some Sequence<String>) { rest = Array(args) }

    mutating func next() -> String? {
        rest.isEmpty ? nil : rest.removeFirst()
    }

    /// The next positional argument, or an error naming what was expected.
    mutating func required(_ what: String) throws -> String {
        guard let i = rest.firstIndex(where: { !$0.hasPrefix("--") }) else {
            throw CLIError("missing \(what)\n\n\(usage)")
        }
        return rest.remove(at: i)
    }

    /// Whether the flag `name` is present, removing it.
    mutating func flag(_ name: String) -> Bool {
        guard let i = rest.firstIndex(of: name) else { return false }
        rest.remove(at: i)
        return true
    }

    /// Anything not consumed yet, so a typo is an error rather than ignored.
    func checkEmpty() throws {
        if let unexpected = rest.first { throw CLIError("unexpected argument \"\(unexpected)\"\n\n\(usage)") }
    }

    /// The value after `name`, removing both; nil when the option is absent.
    mutating func option(_ name: String) throws -> String? {
        guard let i = rest.firstIndex(of: name) else { return nil }
        guard i + 1 < rest.count else { throw CLIError("\(name) needs a value") }
        let value = rest[i + 1]
        rest.removeSubrange(i...(i + 1))
        return value
    }
}

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s + " " : s.padding(toLength: width, withPad: " ", startingAt: 0)
}

/// The app's version when this binary runs from `CallTap.app/Contents/Helpers/`, else "dev".
func cliVersion() -> String {
    guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "dev" }
    let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
    guard contents.lastPathComponent == "Contents",
          let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
          let version = info["CFBundleShortVersionString"] as? String
    else { return "dev" }
    let build = info["CFBundleVersion"] as? String
    return build.map { "\(version) (\($0))" } ?? version
}

/// "1:02:03" or "2:03".
func clockString(_ seconds: Double) -> String {
    let s = Int(max(0, seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

import Foundation
import Testing

/// Every `L("…")` key in the app's sources must exist in every string table,
/// and no table may keep keys the code no longer uses.
@Suite struct L10nCoverageTests {
    static let appDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let sources = appDir.appendingPathComponent("Sources/CallTapApp")

    /// Keys as Foundation sees them: interpolations become `%@`.
    static func keysInSources() throws -> Set<String> {
        var keys = Set<String>()
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)!
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = Array(try String(contentsOf: url, encoding: .utf8))
            var i = 0
            while i < text.count - 2 {
                let isCall = text[i] == "L" && text[i + 1] == "(" && text[i + 2] == "\""
                    && (i == 0 || !(text[i - 1].isLetter || text[i - 1].isNumber || text[i - 1] == "_"))
                if isCall, let (key, _) = literal(text, from: i + 2) { keys.insert(key) }
                i += 1
            }
        }
        return keys
    }

    /// Parses a Swift string literal starting at the opening quote.
    static func literal(_ s: [Character], from start: Int) -> (String, Int)? {
        var i = start + 1
        var out = ""
        while i < s.count {
            let c = s[i]
            if c == "\\" {
                let n = s[i + 1]
                if n == "(" {
                    var depth = 1
                    var j = i + 2
                    while depth > 0 && j < s.count {
                        if s[j] == "\"" { j = literal(s, from: j)?.1 ?? s.count; continue }
                        if s[j] == "(" { depth += 1 } else if s[j] == ")" { depth -= 1 }
                        j += 1
                    }
                    out += "%@"
                    i = j
                    continue
                }
                out.append(n == "n" ? "\n" : n == "t" ? "\t" : n)
                i += 2
                continue
            }
            if c == "\"" { return (out, i + 1) }
            out.append(c)
            i += 1
        }
        return nil
    }

    static func table(_ language: String) throws -> [String: String] {
        let url = sources.appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
        return try #require(NSDictionary(contentsOf: url) as? [String: String])
    }

    @Test(arguments: ["en", "zh-Hans"])
    func tableMatchesSources(_ language: String) throws {
        let keys = try Self.keysInSources()
        #expect(keys.count > 100)
        let table = try Self.table(language)
        let missing = keys.subtracting(table.keys).sorted()
        let unused = Set(table.keys).subtracting(keys).sorted()
        #expect(missing.isEmpty, "missing in \(language): \(missing)")
        #expect(unused.isEmpty, "unused in \(language): \(unused)")
    }

    @Test func chineseKeepsEveryPlaceholder() throws {
        for (key, value) in try Self.table("zh-Hans") {
            let expected = key.components(separatedBy: "%@").count - 1
            let found = value.components(separatedBy: "%@").count - 1
                + (value.components(separatedBy: "$@").count - 1)
            #expect(found == expected, "\(key) → \(value)")
        }
    }
}

import Foundation

/// How the library discards a file or folder. The library never deletes
/// anything a person might want back; it hands the item to a `Trasher`.
///
/// Production code uses `.system` (the user's Trash, so Finder's Put Back
/// works). Tests inject `.into(_:)` so a test run never fills the real Trash.
public struct Trasher: Sendable {
    private let body: @Sendable (URL) throws -> URL?

    /// - Parameter body: moves the item away and returns where it went, if known.
    public init(_ body: @escaping @Sendable (URL) throws -> URL?) {
        self.body = body
    }

    /// Moves `url` out of the library. Returns the item's new location when known.
    @discardableResult
    public func trash(_ url: URL) throws -> URL? {
        try body(url)
    }

    /// The user's Trash via `FileManager.trashItem`.
    public static let system = Trasher { url in
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }

    /// Moves items into `directory` (created on demand), adding a numeric
    /// suffix when a name is already taken, like Finder does in the Trash.
    public static func into(_ directory: URL) -> Trasher {
        Trasher { url in
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = url.lastPathComponent
            var target = directory.appendingPathComponent(name)
            var n = 2
            while fm.fileExists(atPath: target.path) {
                let stem = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension
                target = directory.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
                n += 1
            }
            try fm.moveItem(at: url, to: target)
            return target
        }
    }
}

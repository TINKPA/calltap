import CallTapCore
import Foundation

/// Turns prototype folders (`<query>-<ISO time>/` with remote/mic files) into
/// library sessions in place by writing a `session.json`. Never moves audio (§5.5, §12).
public enum LegacyImporter {
    public struct Report: Sendable, Equatable {
        public var imported: Int
        public var skipped: [String]
    }

    public static func importFolders(in root: URL) async throws -> Report {
        throw NotImplemented("LegacyImporter.importFolders")
    }
}

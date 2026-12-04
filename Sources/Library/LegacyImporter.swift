import CallTapCore
import CryptoKit
import Foundation

/// Turns prototype folders (`<query>-<ISO time>/` with remote/mic files) into
/// library sessions in place by writing a `session.json`. Never moves audio (§5.5, §12).
///
/// Prototype folder shape, as found in real libraries:
/// - name `<query>-yyyy-MM-ddTHH-mm-ssZ` (UTC; colons replaced by dashes), where
///   `<query>` is what the recorder was told to watch: a bundle ID
///   (`us.zoom.xos`, `com.apple.FaceTime`) or a process-name fragment
///   (`avconferenced`, `xinWeChat`);
/// - `remote.caf|m4a` and `mic.caf|m4a`; a CAF of exactly its header (4096 bytes)
///   means that side got no audio;
/// - dashboard leftovers such as `.dash_remote_fs.m4a` (hidden, ignored);
/// - sometimes a `transcript.md` (or `summary.md`) written by hand or by a script.
///
/// Importing is idempotent: folders that already have a manifest are left
/// alone, and the session id is derived from the folder name, so importing a
/// folder again after its manifest was lost yields the same id.
public enum LegacyImporter {
    public struct Report: Sendable, Equatable {
        /// Folders imported (or, in a dry run, that would be).
        public var imported: Int
        /// Names of folders that look like recordings but were not imported
        /// (unrecognised name, no audio, or still being written).
        public var skipped: [String]
        /// Folders that already had a `session.json`.
        public var alreadyImported: Int = 0
        /// Names of the folders counted in `imported`, in name order.
        public var importedFolders: [String] = []
    }

    /// Display name and bundle ID for a prototype `<query>`.
    public struct AppIdentity: Sendable, Equatable {
        public var name: String
        public var bundleID: String
        public init(name: String, bundleID: String) {
            self.name = name
            self.bundleID = bundleID
        }
    }

    /// Maps a prototype query to an app; return nil to use the built-in table.
    /// The app passes a lookup into its `AppCatalog`, which Library cannot import.
    public typealias AppResolver = @Sendable (String) -> AppIdentity?

    /// Detection trigger recorded on imported sessions.
    public static let trigger = "legacyImport"
    /// Health flag prefix for a track whose file holds no audio, e.g. "emptyTrack.remote".
    public static let emptyTrackFlagPrefix = "emptyTrack."
    /// Folders whose audio changed more recently than this are assumed to be
    /// recording right now and are left for a later run.
    public static let activeSeconds: TimeInterval = Compressor.settleSeconds

    public static func importFolders(in root: URL) async throws -> Report {
        try await importFolders(in: root, resolveApp: { _ in nil })
    }

    /// - Parameter dryRun: read every folder and report what would be
    ///   imported, but write nothing.
    public static func importFolders(in root: URL, resolveApp: AppResolver, now: Date = Date(),
                                     dryRun: Bool = false) async throws -> Report {
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey],
                                                 options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var report = Report(imported: 0, skipped: [])
        for folder in entries {
            try Task.checkCancellation()
            let manifestURL = folder.appendingPathComponent(SessionStore.manifestName)
            if fm.fileExists(atPath: manifestURL.path) {
                report.alreadyImported += 1
                continue
            }
            do {
                guard let manifest = try await manifest(for: folder, resolveApp: resolveApp, now: now) else {
                    report.skipped.append(folder.lastPathComponent)
                    continue
                }
                // Re-check: another importer may have written it meanwhile.
                guard !fm.fileExists(atPath: manifestURL.path) else {
                    report.alreadyImported += 1
                    continue
                }
                if !dryRun { try SessionStore.writeManifest(manifest, to: manifestURL) }
                report.imported += 1
                report.importedFolders.append(folder.lastPathComponent)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Log.library.error("""
                    legacy import skipped \(folder.lastPathComponent, privacy: .public): \
                    \(String(describing: error), privacy: .public)
                    """)
                report.skipped.append(folder.lastPathComponent)
            }
        }
        Log.library.info("""
            legacy import\(dryRun ? " (dry run)" : "", privacy: .public): \(report.imported) imported, \
            \(report.alreadyImported) already, \(report.skipped.count) skipped
            """)
        return report
    }

    /// The manifest for one prototype folder, or nil if it is not one (or is still recording).
    static func manifest(for folder: URL, resolveApp: AppResolver, now: Date) async throws -> SessionManifest? {
        guard let (query, startedAt) = parseFolderName(folder.lastPathComponent) else { return nil }
        let fm = FileManager.default

        var tracks: [TrackEntry] = []
        var flags: [String] = []
        for name in [TrackEntry.Name.remote, .mic] {
            // Prefer the compressed file; a CAF left beside it is cleaned up by Compressor later.
            guard let file = ["m4a", "caf"].map({ "\(name.rawValue).\($0)" })
                .first(where: { fm.fileExists(atPath: folder.appendingPathComponent($0).path) })
            else { continue }
            let url = folder.appendingPathComponent(file)
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            if let modified = values.contentModificationDate, now.timeIntervalSince(modified) < activeSeconds {
                return nil
            }
            var entry = TrackEntry(name: name, file: file, codec: file.hasSuffix(".m4a") ? .aac : .caf)
            if entry.codec == .caf, (values.fileSize ?? 0) <= Compressor.headerOnlyBytes {
                flags.append(emptyTrackFlagPrefix + name.rawValue)
            } else {
                (entry.duration, entry.peakDB) = try await AudioWork.run { isCancelled in
                    (try AudioWork.duration(of: url), try AudioWork.peakDB(of: url, isCancelled: isCancelled))
                }
                if entry.duration == 0 { flags.append(emptyTrackFlagPrefix + name.rawValue) }
            }
            tracks.append(entry)
        }
        guard !tracks.isEmpty else { return nil }

        let app = resolveApp(query) ?? builtInIdentity(for: query)
        var manifest = SessionManifest(id: stableID(forFolderNamed: folder.lastPathComponent),
                                       app: app.name, bundleID: app.bundleID, startedAt: startedAt,
                                       detection: DetectionInfo(mode: .auto, trigger: trigger, healthFlags: flags))
        manifest.tracks = tracks
        manifest.endedAt = startedAt.addingTimeInterval(tracks.map(\.duration).max() ?? 0)
        for (file, keyPath) in [("transcript.md", \SessionManifest.transcript), ("summary.md", \.summary)]
        where fm.fileExists(atPath: folder.appendingPathComponent(file).path) {
            manifest[keyPath: keyPath] = .done(file: file, engine: trigger, locale: nil)
        }
        return manifest
    }

    /// `us.zoom.xos-2026-11-01T21-53-34Z` → ("us.zoom.xos", that instant in UTC).
    static func parseFolderName(_ name: String) -> (query: String, startedAt: Date)? {
        let stampLength = "yyyy-MM-ddTHH-mm-ssZ".count
        guard name.count > stampLength + 1 else { return nil }
        let stamp = String(name.suffix(stampLength))
        let prefix = name.dropLast(stampLength)
        guard prefix.hasSuffix("-"), let date = stampFormatter.date(from: stamp) else { return nil }
        let query = String(prefix.dropLast())
        return query.isEmpty ? nil : (query, date)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        f.isLenient = false
        return f
    }()

    /// Apps the prototype was pointed at. Anything else: a dotted query is
    /// taken as a bundle ID, a bare one as a process name.
    static func builtInIdentity(for query: String) -> AppIdentity {
        switch query.lowercased() {
        case "facetime", "com.apple.facetime": AppIdentity(name: "FaceTime", bundleID: "com.apple.FaceTime")
        // FaceTime audio and Continuity iPhone calls both run in avconferenced.
        case "avconferenced", "com.apple.avconferenced":
            AppIdentity(name: "FaceTime", bundleID: "com.apple.avconferenced")
        case "zoom", "us.zoom.xos": AppIdentity(name: "Zoom", bundleID: "us.zoom.xos")
        case "wechat", "xinwechat", "com.tencent.xinwechat":
            AppIdentity(name: "WeChat", bundleID: "com.tencent.xinWeChat")
        default:
            query.contains(".")
                ? AppIdentity(name: query.split(separator: ".").last.map(String.init) ?? query, bundleID: query)
                : AppIdentity(name: query, bundleID: "")
        }
    }

    /// A UUID (version 5 layout, SHA-1) from the folder name, so re-imports agree.
    static func stableID(forFolderNamed name: String) -> UUID {
        var bytes = Array(Insecure.SHA1.hash(data: Data((namespace + name).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static let namespace = CallTapIdentity.bundleIDPrefix + ".legacy/"
}

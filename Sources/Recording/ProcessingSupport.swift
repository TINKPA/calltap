import CallTapCore
import Foundation
import Hooks
import Library
import Summary
import Transcription

/// The Settings the post-processing queue reads at each step, so a change
/// (locale, summary off, new hook) applies to the next step without a restart.
public struct ProcessingOptions: Sendable, Equatable {
    public var transcriptionEnabled: Bool
    public var locale: Locale
    public var summaryEnabled: Bool
    /// Executable run after each session (§5.8); nil or empty = none.
    public var hookPath: String?

    public init(transcriptionEnabled: Bool = true, locale: Locale = .current,
                summaryEnabled: Bool = true, hookPath: String? = nil) {
        self.transcriptionEnabled = transcriptionEnabled
        self.locale = locale
        self.summaryEnabled = summaryEnabled
        self.hookPath = hookPath
    }

    public init(_ settings: CallTapSettings) {
        self.init(transcriptionEnabled: settings.transcriptionEnabled,
                  locale: Locale(identifier: settings.transcriptionLocale),
                  summaryEnabled: settings.summaryEnabled, hookPath: settings.hookPath)
    }
}

/// The work each step calls out to. Live engines in the app; fakes in tests.
struct ProcessingEngines: Sendable {
    var compress: @Sendable (TrackEntry, URL) async throws -> TrackEntry
    var transcriber: @Sendable (Locale) async -> (any Transcriber)?
    var summarizer: any Summarizer
    var summarizerID: String
    var runHook: @Sendable (URL, URL, SessionManifest) async throws -> HookStatus
    /// Compress a CAF only after it has been idle this long (§5.5).
    var settleSeconds: TimeInterval

    static let live = ProcessingEngines(
        compress: { try await Compressor.compress(track: $0, in: $1) },
        transcriber: { await TranscriberChooser.engine(for: $0) },
        summarizer: FoundationModelsSummarizer(),
        summarizerID: "apple.foundationmodels",
        runHook: { try await PostSessionHook(executable: $0).run(sessionDir: $1, manifest: $2) },
        settleSeconds: Compressor.settleSeconds)
}

/// Files the pipeline writes into a session folder.
enum ArtifactFile {
    static let transcript = "transcript.md"
    /// Machine-readable transcript: summaries and retries read it, and the
    /// Library uses its exact times for click-to-seek.
    static let transcriptJSON = "transcript.json"
    static let summary = "summary.md"
}

enum ArtifactWriter {
    /// Writes `data` as `name` in `folder`. An existing file is moved to the
    /// Trash only after the new one is safely on disk (§7: re-transcribing
    /// never overwrites). Where the volume has no Trash, the old file is kept
    /// beside the new one with a "previous" suffix instead.
    static func replace(_ name: String, in folder: URL, with data: Data) throws {
        let fm = FileManager.default
        let target = folder.appendingPathComponent(name)
        let staged = folder.appendingPathComponent(".\(name).new")
        try data.write(to: staged, options: .atomic)
        if fm.fileExists(atPath: target.path) {
            do {
                try fm.trashItem(at: target, resultingItemURL: nil)
            } catch {
                let ext = target.pathExtension
                let base = target.deletingPathExtension().lastPathComponent
                let stamp = Int(Date().timeIntervalSince1970)
                try fm.moveItem(at: target, to: folder.appendingPathComponent("\(base) previous \(stamp).\(ext)"))
            }
        }
        try fm.moveItem(at: staged, to: target)
    }

    /// `summary.md` body.
    static func summaryMarkdown(_ s: SessionSummary) -> String {
        var out = "# \(s.title)\n"
        if !s.bullets.isEmpty {
            out += "\n" + s.bullets.map { "- \($0)" }.joined(separator: "\n") + "\n"
        }
        if !s.actionItems.isEmpty {
            out += "\n## Action items\n\n" + s.actionItems.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n"
        }
        return out
    }

    /// The title line of an existing `summary.md`, if any.
    static func summaryTitle(in folder: URL) -> String? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent(ArtifactFile.summary), encoding: .utf8),
              let first = text.split(separator: "\n", maxSplits: 1).first, first.hasPrefix("# ")
        else { return nil }
        return String(first.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    }

    /// `transcript.md` heading: "14:03 · Zoom · 57 min".
    static func transcriptHeading(_ m: SessionManifest) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let seconds = m.tracks.map(\.duration).max().flatMap { $0 > 0 ? $0 : nil }
            ?? m.endedAt.map { $0.timeIntervalSince(m.startedAt) } ?? 0
        let minutes = max(1, Int((seconds / 60).rounded()))
        return "\(f.string(from: m.startedAt)) · \(m.app) · \(minutes) min"
    }
}

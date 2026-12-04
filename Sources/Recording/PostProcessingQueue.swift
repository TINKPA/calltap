import CallTapCore
import Foundation
import Hooks
import Library
import os
import Summary
import Transcription

/// `finished → compress → transcribe (two tracks in parallel) → merge → summarize → hook` (§7).
/// Persistent (`queue.json` in Application Support) so a quit or crash resumes;
/// one session at a time; pauses while a call is being recorded.
///
/// A step that cannot produce its file records why in the manifest
/// (`.failed` / `.unavailable`) and the session moves on, so the hook always
/// runs. Only a session that disappeared (moved to the Trash) leaves the queue early.
public actor PostProcessingQueue {
    public enum Step: String, Codable, Sendable, CaseIterable {
        case compress, transcribe, merge, summarize, hook

        /// The step after this one, nil after the last.
        var following: Step? {
            let all = Self.allCases
            let i = all.firstIndex(of: self)!
            return i + 1 < all.count ? all[i + 1] : nil
        }
        var order: Int { Self.allCases.firstIndex(of: self)! }
    }

    /// Progress for the UI: which session is at which step.
    public struct Update: Sendable, Equatable {
        public let sessionID: UUID
        public let step: Step?
        /// 0…1 within the step when known.
        public let fraction: Double?
        public let finished: Bool
        public let error: String?
        public init(sessionID: UUID, step: Step?, fraction: Double?, finished: Bool, error: String?) {
            self.sessionID = sessionID
            self.step = step
            self.fraction = fraction
            self.finished = finished
            self.error = error
        }
    }

    /// One session in the queue. Segments live here between transcribe and
    /// merge, so a restart in between does not transcribe again.
    struct Item: Codable, Sendable, Equatable {
        var id: UUID
        var next: Step
        var remote: [Segment]?
        var mic: [Segment]?
        var engine: String?
        var locale: String?
    }

    private struct StateFile: Codable {
        var schema = 1
        var items: [Item]
    }

    public nonisolated let updates: AsyncStream<Update>
    private let continuation: AsyncStream<Update>.Continuation
    private let store: SessionStore
    private let stateFile: URL
    private let options: @Sendable () async -> ProcessingOptions
    private let engines: ProcessingEngines

    private var items: [Item]
    private var paused = false
    private var worker: Task<Void, Never>?

    /// A queue with default options (transcription and summary on, current locale, no hook).
    public init(store: SessionStore, stateFile: URL) {
        self.init(store: store, stateFile: stateFile, options: { ProcessingOptions() })
    }

    /// `options` is read before each step, so Settings changes apply right away.
    public init(store: SessionStore, stateFile: URL, options: @escaping @Sendable () async -> ProcessingOptions) {
        self.init(store: store, stateFile: stateFile, options: options, engines: .live)
    }

    init(store: SessionStore, stateFile: URL, options: @escaping @Sendable () async -> ProcessingOptions,
         engines: ProcessingEngines) {
        self.store = store
        self.stateFile = stateFile
        self.options = options
        self.engines = engines
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        items = Self.load(stateFile)
    }

    /// Adds a finished session at the end of the queue (no-op if already queued).
    public func enqueue(_ id: UUID) {
        guard !items.contains(where: { $0.id == id }) else { return }
        items.append(Item(id: id, next: .compress))
        save()
        kick()
    }

    /// Re-runs `step` and every step after it.
    public func retry(_ id: UUID, from step: Step) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            if step.order < items[i].next.order { items[i].next = step }
            if step.order <= Step.transcribe.order { items[i].remote = nil; items[i].mic = nil }
        } else {
            // Segments are gone once a session leaves the queue; merging again means transcribing again.
            items.append(Item(id: id, next: step == .merge ? .transcribe : step))
        }
        save()
        kick()
    }

    /// Paused while a call is recorded: the step in progress finishes, the next one waits.
    public func setPaused(_ paused: Bool) {
        self.paused = paused
        if !paused { kick() }
    }

    /// Starts working through what `queue.json` held at launch.
    public func resume() {
        kick()
    }

    /// Sessions waiting or in progress, in order.
    public func pending() -> [UUID] { items.map(\.id) }

    public var isPaused: Bool { paused }

    /// Waits until the worker has nothing left to do (or is paused). For tests.
    func waitUntilIdle() async {
        while let current = worker { await current.value }
    }

    // MARK: - Worker

    private func kick() {
        guard worker == nil, !paused, !items.isEmpty else { return }
        worker = Task(priority: .background) { await self.drain() }
    }

    private func drain() async {
        while !paused, let item = items.first {
            let step = item.next
            emit(item.id, step)
            do {
                try await run(step, for: item.id)
            } catch {
                // The session is gone (trashed, library moved): nothing more to do for it.
                Log.session.error("queue dropped \(item.id, privacy: .public) at \(step.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
                items.removeAll { $0.id == item.id }
                save()
                emit(item.id, nil, finished: true, error: error.localizedDescription)
                continue
            }
            advance(item.id, past: step)
        }
        worker = nil
    }

    /// Moves `id` to the step after `step`, unless a retry moved it meanwhile.
    private func advance(_ id: UUID, past step: Step) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].next == step else { return }
        if let next = step.following {
            items[i].next = next
        } else {
            items.remove(at: i)
            emit(id, nil, finished: true)
        }
        save()
    }

    private func run(_ step: Step, for id: UUID) async throws {
        switch step {
        case .compress: try await compress(id)
        case .transcribe: try await transcribe(id)
        case .merge: try await merge(id)
        case .summarize: try await summarize(id)
        case .hook: try await runHook(id)
        }
    }

    // MARK: - Steps

    private func compress(_ id: UUID) async throws {
        let (folder, manifest) = try await read(id)
        var tracks = manifest.tracks
        var failures: [String] = []
        for i in tracks.indices where tracks[i].codec == .caf {
            let file = folder.appendingPathComponent(tracks[i].file)
            guard FileManager.default.fileExists(atPath: file.path) else {
                tracks[i] = Self.alreadyCompressed(tracks[i], in: folder) ?? tracks[i]
                continue
            }
            await settle(file)
            do {
                tracks[i] = try await engines.compress(tracks[i], folder)
            } catch {
                failures.append("\(tracks[i].name.rawValue): \(error)")
            }
        }
        let compressed = tracks, failed = !failures.isEmpty
        try await store.update(id) { m in
            m.tracks = compressed
            if failed, !m.detection.healthFlags.contains(HealthFlag.compressionFailed) {
                m.detection.healthFlags.append(HealthFlag.compressionFailed)
            }
        }
        if failed {
            let message = failures.joined(separator: "; ")
            Log.library.error("compression kept the CAF: \(message, privacy: .public)")
            emit(id, .compress, error: message)
        }
    }

    /// A crash after the AAC was written and the CAF trashed, but before the
    /// manifest was updated, leaves `remote.m4a` next to a manifest naming `remote.caf`.
    private static func alreadyCompressed(_ track: TrackEntry, in folder: URL) -> TrackEntry? {
        let m4a = (track.file as NSString).deletingPathExtension + ".m4a"
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(m4a).path) else { return nil }
        var t = track
        t.file = m4a
        t.codec = .aac
        return t
    }

    /// Waits until `file` has not been written for `settleSeconds`.
    private func settle(_ file: URL) async {
        guard engines.settleSeconds > 0,
              let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return }
        let wait = engines.settleSeconds - Date().timeIntervalSince(modified)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
    }

    private func transcribe(_ id: UUID) async throws {
        let (folder, manifest) = try await read(id)
        let opts = await options()
        guard opts.transcriptionEnabled else {
            return try await setTranscript(id, .unavailable(reason: String(localized: "Transcription is turned off in Settings.")))
        }
        let engine: any Transcriber
        switch await OnDeviceTranscription.engine(for: opts.locale, choose: engines.transcriber) {
        case .success(let e): engine = e
        case .failure(let why): return try await setTranscript(id, .unavailable(reason: why.description))
        }
        try await setTranscript(id, .pending)

        func track(_ name: TrackEntry.Name) -> (URL, Double)? {
            manifest.tracks.first { $0.name == name }.map { (folder.appendingPathComponent($0.file), $0.duration) }
        }
        let progress = TranscriptionProgress(id: id, continuation: continuation)
        async let them = Self.segments(of: track(.remote), engine: engine, locale: opts.locale) {
            progress.report(remote: $0)
        }
        async let me = Self.segments(of: track(.mic), engine: engine, locale: opts.locale) {
            progress.report(mic: $0)
        }
        do {
            let (remote, mic) = try await (them, me)
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].remote = remote
            items[i].mic = mic
            items[i].engine = OnDeviceTranscription.id(of: engine)
            items[i].locale = opts.locale.identifier(.bcp47)
            save()
        } catch {
            try await setTranscript(id, .failed(message: error.localizedDescription))
            emit(id, .transcribe, error: error.localizedDescription)
        }
    }

    /// All segments of one track; a missing track or file has none.
    private static func segments(of track: (URL, Double)?, engine: any Transcriber, locale: Locale,
                                 progress: @Sendable (Double) -> Void) async throws -> [Segment] {
        guard let (url, duration) = track, FileManager.default.fileExists(atPath: url.path) else { return [] }
        var out: [Segment] = []
        for try await segment in engine.transcribe(url, locale: locale) {
            out.append(segment)
            if duration > 0 { progress(min(1, segment.end / duration)) }
        }
        progress(1)
        return out
    }

    private func merge(_ id: UUID) async throws {
        guard let item = items.first(where: { $0.id == id }), let remote = item.remote, let mic = item.mic else {
            return   // transcription was off, unavailable or failed; the manifest already says which
        }
        let (folder, manifest) = try await read(id)
        let transcript = TranscriptMerger.merge(me: mic, them: remote)
        let markdown = TranscriptMerger.markdown(transcript, heading: ArtifactWriter.transcriptHeading(manifest))
        do {
            try ArtifactWriter.replace(ArtifactFile.transcriptJSON, in: folder,
                                       with: SessionManifest.encoder.encode(transcript))
            try ArtifactWriter.replace(ArtifactFile.transcript, in: folder, with: Data(markdown.utf8))
        } catch {
            try await setTranscript(id, .failed(message: error.localizedDescription))
            emit(id, .merge, error: error.localizedDescription)
            return
        }
        let status = ArtifactStatus.done(file: ArtifactFile.transcript, engine: item.engine ?? "", locale: item.locale)
        let echo = transcript.echoDropped
        try await store.update(id) { m in
            m.transcript = status
            m.detection.echoSegmentsDropped = echo
        }
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].remote = nil
            items[i].mic = nil
            save()
        }
    }

    private func summarize(_ id: UUID) async throws {
        let (folder, manifest) = try await read(id)
        let opts = await options()
        guard opts.summaryEnabled else {
            return try await setSummary(id, .unavailable(reason: String(localized: "Summaries are turned off in Settings.")))
        }
        guard case .done = manifest.transcript,
              let data = try? Data(contentsOf: folder.appendingPathComponent(ArtifactFile.transcriptJSON)),
              let transcript = try? SessionManifest.decoder.decode(Transcript.self, from: data)
        else {
            return try await setSummary(id, .unavailable(reason: String(localized: "There is no transcript to summarize.")))
        }
        guard !transcript.lines.isEmpty else {
            return try await setSummary(id, .unavailable(reason: String(localized: "No speech was recognized.")))
        }
        switch await engines.summarizer.availability() {
        case .ready: break
        case .needsDownload:
            return try await setSummary(id, .unavailable(reason: String(localized: "The Apple Intelligence model is still downloading. Retry later.")))
        case .unsupported(let reason):
            return try await setSummary(id, .unavailable(reason: reason))
        }
        try await setSummary(id, .pending)

        let summary: SessionSummary
        do {
            summary = try await engines.summarizer.summarize(transcript, locale: opts.locale)
            let previousTitle = ArtifactWriter.summaryTitle(in: folder)
            try ArtifactWriter.replace(ArtifactFile.summary, in: folder,
                                       with: Data(ArtifactWriter.summaryMarkdown(summary).utf8))
            let status = ArtifactStatus.done(file: ArtifactFile.summary, engine: engines.summarizerID,
                                             locale: opts.locale.identifier(.bcp47))
            let title = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
            try await store.update(id) { m in
                m.summary = status
                // The summary names the session unless the user renamed it.
                if !title.isEmpty, m.userTitle == nil || m.userTitle == previousTitle { m.userTitle = title }
            }
        } catch {
            try await setSummary(id, .failed(message: error.localizedDescription))
            emit(id, .summarize, error: error.localizedDescription)
        }
    }

    private func runHook(_ id: UUID) async throws {
        guard let path = await options().hookPath, !path.isEmpty else { return }
        let (folder, manifest) = try await read(id)
        let executable = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let status: HookStatus
        do {
            status = try await engines.runHook(executable, folder, manifest)
        } catch {
            status = HookStatus(exitCode: nil, stderrTail: String(describing: error), duration: 0,
                                timedOut: false, ranAt: Date())
            emit(id, .hook, error: error.localizedDescription)
        }
        try await store.update(id) { $0.hook = status }
    }

    // MARK: - Helpers

    private func read(_ id: UUID) async throws -> (URL, SessionManifest) {
        let folder = try await store.folder(for: id)
        let manifest = try SessionManifest.decoder.decode(SessionManifest.self,
                                                          from: Data(contentsOf: folder.manifestURL))
        return (folder.url, manifest)
    }

    private func setTranscript(_ id: UUID, _ status: ArtifactStatus) async throws {
        try await store.update(id) { $0.transcript = status }
    }

    private func setSummary(_ id: UUID, _ status: ArtifactStatus) async throws {
        try await store.update(id) { $0.summary = status }
    }

    private func emit(_ id: UUID, _ step: Step?, fraction: Double? = nil, finished: Bool = false, error: String? = nil) {
        continuation.yield(Update(sessionID: id, step: step, fraction: fraction, finished: finished, error: error))
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(StateFile(items: items)).write(to: stateFile, options: .atomic)
        } catch {
            Log.session.error("queue.json not saved: \(String(describing: error), privacy: .public)")
        }
    }

    private static func load(_ url: URL) -> [Item] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode(StateFile.self, from: data).items
        } catch {
            Log.session.error("queue.json unreadable, starting empty: \(String(describing: error), privacy: .public)")
            return []
        }
    }
}

/// Combines the two tracks' progress into one fraction (the slower track wins).
private final class TranscriptionProgress: Sendable {
    private let id: UUID
    private let continuation: AsyncStream<PostProcessingQueue.Update>.Continuation
    private let fractions = OSAllocatedUnfairLock(initialState: (remote: 0.0, mic: 0.0))

    init(id: UUID, continuation: AsyncStream<PostProcessingQueue.Update>.Continuation) {
        self.id = id
        self.continuation = continuation
    }

    func report(remote: Double) {
        publish(fractions.withLock { $0.remote = remote; return min($0.remote, $0.mic) })
    }

    func report(mic: Double) {
        publish(fractions.withLock { $0.mic = mic; return min($0.remote, $0.mic) })
    }

    private func publish(_ fraction: Double) {
        continuation.yield(.init(sessionID: id, step: .transcribe, fraction: fraction, finished: false, error: nil))
    }
}

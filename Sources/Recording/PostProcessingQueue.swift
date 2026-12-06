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
///
/// A session whose CAFs are still being written (`Compressor.Failure.notSettled`)
/// waits its turn without blocking the sessions behind it, and so does one
/// whose library folder is missing (an unmounted disk). Each session
/// remembers the library it was recorded into, so changing the library folder
/// (`setStore`) never strands work already queued.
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
        /// Path of the library the session lives in; nil (an older queue.json) = the current one.
        var root: String?
        /// Not before this time: its audio was still being written.
        var notBefore: Date?
    }

    /// The compress step found audio still being written; try again at `until`.
    private struct Deferral: Error {
        let until: Date
    }

    private struct StateFile: Codable {
        var schema = 1
        var items: [Item]
    }

    public nonisolated let updates: AsyncStream<Update>
    private let continuation: AsyncStream<Update>.Continuation
    /// The library new sessions are queued in.
    public private(set) var store: SessionStore
    /// Every library a queued session lives in, by root path.
    private var stores: [String: SessionStore] = [:]
    private let stateFile: URL
    private let options: @Sendable () async -> ProcessingOptions
    private let engines: ProcessingEngines
    /// How long a session waits when its library folder is missing (an
    /// external disk not mounted yet) before it is tried again.
    private let offlineRetrySeconds: TimeInterval

    private var items: [Item]
    private var paused = false
    private var worker: Task<Void, Never>?
    /// The worker's wait for a deferred session; cancelled when new work arrives.
    private var sleeper: Task<Void, Never>?

    /// A queue with default options (transcription and summary on, current locale, no hook).
    public init(store: SessionStore, stateFile: URL) {
        self.init(store: store, stateFile: stateFile, options: { ProcessingOptions() })
    }

    /// `options` is read before each step, so Settings changes apply right away.
    /// `settleSeconds` is how long a CAF must sit unwritten before it is
    /// compressed (§5.5); a tool processing a session it knows is closed passes 0.
    public init(store: SessionStore, stateFile: URL, settleSeconds: TimeInterval = Compressor.settleSeconds,
                options: @escaping @Sendable () async -> ProcessingOptions) {
        self.init(store: store, stateFile: stateFile, options: options,
                  engines: .live(settleSeconds: settleSeconds))
    }

    init(store: SessionStore, stateFile: URL, options: @escaping @Sendable () async -> ProcessingOptions,
         engines: ProcessingEngines, offlineRetrySeconds: TimeInterval = 60) {
        self.offlineRetrySeconds = offlineRetrySeconds
        self.store = store
        self.stateFile = stateFile
        self.options = options
        self.engines = engines
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
        items = Self.load(stateFile)
        stores[Self.key(store.root)] = store
    }

    /// Queues later sessions in `store` (the library folder changed). Sessions
    /// already queued finish in the library they were recorded into.
    public func setStore(_ store: SessionStore) {
        self.store = store
        stores[Self.key(store.root)] = store
    }

    /// Adds a finished session of the current library at the end of the queue
    /// (no-op if already queued).
    public func enqueue(_ id: UUID) {
        guard !items.contains(where: { $0.id == id }) else { return }
        items.append(Item(id: id, next: .compress, root: Self.key(store.root)))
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
            items.append(Item(id: id, next: step == .merge ? .transcribe : step, root: Self.key(store.root)))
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

    /// Waits until the worker has nothing left to do (or is paused). For tests
    /// and `calltap process`.
    public func waitUntilIdle() async {
        while let current = worker { await current.value }
    }

    // MARK: - Worker

    private func kick() {
        guard !paused, !items.isEmpty else { return }
        guard worker == nil else {
            sleeper?.cancel()   // a waiting worker looks again
            return
        }
        worker = Task(priority: .background) { await self.drain() }
    }

    private func drain() async {
        while !paused, !items.isEmpty {
            guard let index = items.firstIndex(where: { ($0.notBefore ?? .distantPast) <= Date() }) else {
                if let wake = items.compactMap(\.notBefore).min() { await sleep(until: wake) }
                continue
            }
            items[index].notBefore = nil
            let item = items[index]
            let step = item.next
            emit(item.id, step)
            do {
                try await run(step, for: item)
            } catch let deferral as Deferral {
                if let i = items.firstIndex(where: { $0.id == item.id }) {
                    items[i].notBefore = deferral.until
                    save()
                }
                // Back to "waiting": the step did not start, so the UI must not keep showing it.
                emit(item.id, nil)
                Log.session.info("queue: \(item.id, privacy: .public) still being written; later")
                continue
            } catch {
                // The whole library is missing (its disk is not mounted yet): keep the
                // session and look again later, rather than forget its processing.
                if !FileManager.default.fileExists(atPath: store(for: item).root.path),
                   let i = items.firstIndex(where: { $0.id == item.id }) {
                    items[i].notBefore = Date().addingTimeInterval(offlineRetrySeconds)
                    save()
                    Log.session.notice("queue: library of \(item.id, privacy: .public) is offline; later")
                    continue
                }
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

    /// Sleeps until `date`, or until `kick()` brings new work.
    private func sleep(until date: Date) async {
        let nap = Task<Void, Never> { try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow))) }
        sleeper = nap
        await nap.value
        sleeper = nil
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

    private func run(_ step: Step, for item: Item) async throws {
        let store = store(for: item)
        switch step {
        case .compress: try await compress(item.id, in: store)
        case .transcribe: try await transcribe(item.id, in: store)
        case .merge: try await merge(item.id, in: store)
        case .summarize: try await summarize(item.id, in: store)
        case .hook: try await runHook(item.id, in: store)
        }
    }

    /// The store of the library `item` was queued in.
    private func store(for item: Item) -> SessionStore {
        guard let root = item.root else { return store }
        if let known = stores[root] { return known }
        let opened = SessionStore(root: URL(fileURLWithPath: root, isDirectory: true), trasher: store.trasher)
        stores[root] = opened
        return opened
    }

    private static func key(_ root: URL) -> String { root.standardizedFileURL.path }

    // MARK: - Steps

    /// Compresses the session's CAFs (`Compressor.compressSession` updates the
    /// manifest, including a refused track's `compressionError`). A refusal or
    /// an encoder error keeps the CAFs and the pipeline goes on with them.
    private func compress(_ id: UUID, in store: SessionStore) async throws {
        _ = try await store.folder(for: id)   // gone: leave the queue
        let continuation = self.continuation
        do {
            let result = try await engines.compress(id, store) { fraction in
                continuation.yield(Update(sessionID: id, step: .compress, fraction: fraction, finished: false, error: nil))
            }
            if !result.failed.isEmpty {
                let message = result.failed.sorted { $0.key.rawValue < $1.key.rawValue }
                    .map { "\($0.key.rawValue): \($0.value)" }.joined(separator: "; ")
                Log.library.error("compression kept the CAF: \(message, privacy: .public)")
                emit(id, .compress, error: message)
            }
        } catch Compressor.Failure.notSettled(let secondsLeft) {
            throw Deferral(until: Date().addingTimeInterval(secondsLeft + 1))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.library.error("compression failed, CAFs kept: \(String(describing: error), privacy: .public)")
            emit(id, .compress, error: error.localizedDescription)
        }
    }

    private func transcribe(_ id: UUID, in store: SessionStore) async throws {
        let (folder, manifest) = try await read(id, in: store)
        let opts = await options()
        guard opts.transcriptionEnabled else {
            return try await store.update(id) {
                $0.transcript = .unavailable(reason: String(localized: "Transcription is turned off in Settings.",
                                                            bundle: .module))
            }
        }
        let engine: any Transcriber
        switch await OnDeviceTranscription.engine(for: opts.locale, choose: engines.transcriber) {
        case .success(let e): engine = e
        case .failure(let why): return try await store.update(id) { $0.transcript = .unavailable(reason: why.description) }
        }
        try await store.update(id) { $0.transcript = .pending }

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
            let message = error.localizedDescription
            try await store.update(id) { $0.transcript = .failed(message: message) }
            emit(id, .transcribe, error: message)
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

    private func merge(_ id: UUID, in store: SessionStore) async throws {
        guard let item = items.first(where: { $0.id == id }), let remote = item.remote, let mic = item.mic else {
            return   // transcription was off, unavailable or failed; the manifest already says which
        }
        let (folder, manifest) = try await read(id, in: store)
        let transcript = TranscriptMerger.merge(me: mic, them: remote)
        let markdown = TranscriptMerger.markdown(transcript, heading: ArtifactWriter.transcriptHeading(manifest))
        do {
            try ArtifactWriter.replace(ArtifactFile.transcriptJSON, in: folder,
                                       with: SessionManifest.encoder.encode(transcript))
            try ArtifactWriter.replace(ArtifactFile.transcript, in: folder, with: Data(markdown.utf8))
        } catch {
            let message = error.localizedDescription
            try await store.update(id) { $0.transcript = .failed(message: message) }
            emit(id, .merge, error: message)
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

    private func summarize(_ id: UUID, in store: SessionStore) async throws {
        let (folder, manifest) = try await read(id, in: store)
        let opts = await options()
        func unavailable(_ reason: String) async throws {
            try await store.update(id) { $0.summary = .unavailable(reason: reason) }
        }
        guard opts.summaryEnabled else {
            return try await unavailable(String(localized: "Summaries are turned off in Settings.", bundle: .module))
        }
        guard case .done = manifest.transcript,
              let data = try? Data(contentsOf: folder.appendingPathComponent(ArtifactFile.transcriptJSON)),
              let transcript = try? SessionManifest.decoder.decode(Transcript.self, from: data)
        else {
            return try await unavailable(String(localized: "There is no transcript to summarize.", bundle: .module))
        }
        guard !transcript.lines.isEmpty else {
            return try await unavailable(String(localized: "No speech was recognized.", bundle: .module))
        }
        switch await engines.summarizer.availability() {
        case .ready: break
        case .needsDownload:
            return try await unavailable(String(localized: "The Apple Intelligence model is still downloading. Retry later.",
                                                bundle: .module))
        case .unsupported(let reason):
            return try await unavailable(reason)
        }
        try await store.update(id) { $0.summary = .pending }

        do {
            let summary = try await engines.summarizer.summarize(transcript, locale: opts.locale)
            let language = SessionSummary.language(of: transcript, fallback: opts.locale)
            let previousTitle = ArtifactWriter.summaryTitle(in: folder)
            try ArtifactWriter.replace(ArtifactFile.summary, in: folder,
                                       with: Data(summary.markdown(in: language).utf8))
            let status = ArtifactStatus.done(file: ArtifactFile.summary, engine: engines.summarizerID,
                                             locale: opts.locale.identifier(.bcp47))
            let title = summary.title.trimmingCharacters(in: .whitespacesAndNewlines)
            try await store.update(id) { m in
                m.summary = status
                // The summary names the session unless the user renamed it.
                if !title.isEmpty, m.userTitle == nil || m.userTitle == previousTitle { m.userTitle = title }
            }
        } catch {
            let message = error.localizedDescription
            try await store.update(id) { $0.summary = .failed(message: message) }
            emit(id, .summarize, error: message)
        }
    }

    private func runHook(_ id: UUID, in store: SessionStore) async throws {
        guard let path = await options().hookPath, !path.isEmpty else { return }
        let (folder, manifest) = try await read(id, in: store)
        let executable = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        let status: HookStatus
        do {
            status = try await engines.runHook(executable, folder, manifest)
        } catch {
            status = HookStatus(exitCode: nil, stderrTail: error.localizedDescription, duration: 0,
                                timedOut: false, ranAt: Date())
            emit(id, .hook, error: error.localizedDescription)
        }
        try await store.update(id) { $0.hook = status }
    }

    // MARK: - Helpers

    private func read(_ id: UUID, in store: SessionStore) async throws -> (URL, SessionManifest) {
        let folder = try await store.folder(for: id)
        return (folder.url, try await store.manifest(for: id))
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

import AppKit
import CallTapCore
import Foundation
import Library
import Recording

/// Everything the detail pane needs for one session, read from its folder.
struct SessionDetail: Equatable, Sendable {
    var manifest: SessionManifest
    var folder: URL
    var transcript: TranscriptDocument?
    var summary: SummaryDocument?
    var remoteAudio: URL?
    var micAudio: URL?
}

/// The library as the UI sees it: manifests, summary titles and live queue
/// progress. The only consumer of `PostProcessingQueue.updates`, so the menu
/// and the Library window read progress from here.
@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var manifests: [SessionManifest] = []
    @Published private(set) var summaryTitles: [UUID: String] = [:]
    @Published private(set) var progress: [UUID: PostProcessingQueue.Update] = [:]
    @Published private(set) var queued: Set<UUID> = []
    @Published private(set) var loadError: String?
    @Published private(set) var hasLoaded = false
    /// The session being recorded right now, shown as "Recording" in lists.
    @Published var liveSessionID: UUID?
    /// Selected session in the Library window; the menu sets it to open one.
    @Published var selection: UUID?

    /// Called when a session finishes processing (for the notification).
    var onFinished: ((SessionListItem) -> Void)?

    private var store: SessionStore?
    private var queue: PostProcessingQueue?
    private var updatesTask: Task<Void, Never>?
    private var timer: Timer?
    private var liveViewers = 0
    static let refreshInterval: TimeInterval = 5

    init() {}

    /// Points the model at a (new) store and queue, e.g. after the library folder changed.
    /// `queue.updates` is one stream with one consumer: cancelling its loop
    /// would end the stream for good, so a new library with the same queue
    /// keeps the loop that is already running.
    func bind(store: SessionStore, queue: PostProcessingQueue) {
        let newLibrary = self.store.map { $0 !== store } ?? false
        self.store = store
        if newLibrary {
            manifests = []
            summaryTitles = [:]
            loadError = nil
            hasLoaded = false
        }
        if self.queue !== queue {
            self.queue = queue
            progress = [:]
            updatesTask?.cancel()
            updatesTask = Task { [weak self] in
                for await update in queue.updates {
                    guard let self else { return }
                    await self.apply(update)
                }
            }
        }
        Task { await reload() }
    }

    private func apply(_ update: PostProcessingQueue.Update) async {
        progress[update.sessionID] = update
        if update.finished || update.step == nil { await reload() }
        if update.finished, update.error == nil,
           let item = items.first(where: { $0.id == update.sessionID }) {
            onFinished?(item)
        }
    }

    var items: [SessionListItem] {
        manifests.map {
            SessionPresentation.item($0, summaryTitle: summaryTitles[$0.id], update: progress[$0.id],
                                     queued: queued.contains($0.id), live: $0.id == liveSessionID)
        }
    }

    func reload() async {
        guard let store else { return }
        do {
            let all = try await store.all()
            // The library may have moved while this read was running.
            guard store === self.store else { return }
            if all != manifests { manifests = all }
            loadError = nil
            await loadSummaryTitles(store: store)
        } catch {
            guard store === self.store else { return }
            loadError = error.localizedDescription
        }
        if let queue { queued = Set(await queue.pending()) }
        hasLoaded = true
    }

    /// Reads only the first heading of each finished summary.
    private func loadSummaryTitles(store: SessionStore) async {
        var titles = summaryTitles
        for m in manifests {
            guard case .done(let file, _, _) = m.summary, titles[m.id] == nil,
                  let folder = try? await store.folder(for: m.id) else { continue }
            let url = folder.url.appendingPathComponent(file)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                titles[m.id] = SummaryDocument.title(in: text)
            }
        }
        if titles != summaryTitles, store === self.store { summaryTitles = titles }
    }

    // MARK: Live refresh while a window shows the library

    func beginLiveUpdates() {
        liveViewers += 1
        Task { await reload() }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
    }

    func endLiveUpdates() {
        liveViewers = max(0, liveViewers - 1)
        if liveViewers == 0 { timer?.invalidate(); timer = nil }
    }

    // MARK: Session actions

    func detail(for id: UUID) async -> SessionDetail? {
        guard let store, let manifest = manifests.first(where: { $0.id == id }),
              let folder = try? await store.folder(for: id).url else { return nil }
        func read(_ status: ArtifactStatus) -> String? {
            guard case .done(let file, _, _) = status else { return nil }
            return try? String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
        }
        func audio(_ name: TrackEntry.Name) -> URL? {
            guard let track = manifest.tracks.first(where: { $0.name == name }) else { return nil }
            let url = folder.appendingPathComponent(track.file)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        return SessionDetail(manifest: manifest, folder: folder,
                             transcript: read(manifest.transcript).map(TranscriptDocument.init(markdown:)),
                             summary: read(manifest.summary).map(SummaryDocument.init(markdown:)),
                             remoteAudio: audio(.remote), micAudio: audio(.mic))
    }

    func reveal(_ id: UUID) async {
        guard let store, let folder = try? await store.folder(for: id) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folder.url])
    }

    func rename(_ id: UUID, to title: String) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try await store?.update(id) { $0.userTitle = trimmed.isEmpty ? nil : trimmed }
        await reload()
    }

    /// Moves the session folder to the Trash (never deletes).
    func trash(_ id: UUID) async throws {
        try await store?.trash(id)
        await reload()
    }

    /// Re-runs `step` and everything after it (§7).
    func retry(_ id: UUID, from step: PostProcessingQueue.Step) async {
        // An old failure would otherwise show until the new run reports.
        progress[id] = nil
        await queue?.retry(id, from: step)
        await reload()
    }
}

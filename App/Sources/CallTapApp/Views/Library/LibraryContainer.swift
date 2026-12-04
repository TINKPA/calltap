import CallTapCore
import Recording
import SwiftUI

/// Binds the Library window to `LibraryModel` and owns the player, the
/// rename sheet and the trash confirmation.
struct LibraryContainer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryModel
    @StateObject private var player = TwoTrackPlayer()
    @State private var search = ""
    @State private var detail: SessionDetail?
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var trashing: UUID?
    @State private var actionError: String?

    var body: some View {
        LibraryView(items: library.items, selection: $library.selection, search: $search,
                    hasLoaded: library.hasLoaded, loadError: library.loadError,
                    rowActions: actions(for:)) {
            detailPane
        }
        .toolbar { toolbar }
        .frame(minWidth: 760, minHeight: 480)
        .onAppear { library.beginLiveUpdates() }
        .onDisappear { library.endLiveUpdates(); player.pause() }
        .task(id: DetailKey(selection: library.selection,
                            manifest: library.manifests.first { $0.id == library.selection })) { await loadDetail() }
        .sheet(isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            RenameSheet(text: $renameText, cancel: { renaming = nil }, save: commitRename)
        }
        .confirmationDialog(L("Move this recording to the Trash?"),
                            isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }),
                            titleVisibility: .visible) {
            Button(L("Move to Trash"), role: .destructive) { commitTrash() }
                .accessibilityIdentifier("library.trash.confirm")
            Button(L("Cancel"), role: .cancel) { trashing = nil }
        } message: {
            Text(L("The session folder, with its audio, transcript and summary, goes to the Trash. You can put it back from there."))
        }
        .alert(L("Something Went Wrong"), isPresented: Binding(get: { actionError != nil },
                                                               set: { if !$0 { actionError = nil } })) {
            Button(L("OK")) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    /// Reload the detail when the selection or its manifest changes (e.g. transcript finished).
    private struct DetailKey: Equatable {
        var selection: UUID?
        var manifest: SessionManifest?
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = library.selection, let item = library.items.first(where: { $0.id == id }), let detail,
           detail.manifest.id == id {
            SessionDetailView(item: item, detail: detail, player: playerState, playerActions: playerActions,
                              retranscribe: actions(for: id).retranscribe)
        } else {
            ContentUnavailableView(L("No Recording Selected"), systemImage: "waveform",
                                   description: Text(L("Choose a recording in the sidebar.")))
        }
    }

    private var playerState: PlayerState {
        PlayerState(isPlaying: player.isPlaying, currentTime: player.currentTime, duration: player.duration,
                    available: player.available, muted: player.muted, solo: player.solo, error: player.loadError)
    }

    private var playerActions: PlayerActions {
        PlayerActions(togglePlay: player.togglePlay,
                      seek: { player.seek(to: $0) },
                      playFrom: { time in player.seek(to: time); if !player.isPlaying { player.play() } },
                      toggleMute: player.toggleMute, toggleSolo: player.toggleSolo)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if let id = library.selection {
            let actions = actions(for: id)
            ToolbarItemGroup {
                Button(L("Show in Finder"), systemImage: "folder", action: actions.reveal)
                    .help(L("Show in Finder"))
                    .accessibilityIdentifier("toolbar.reveal")
                Menu {
                    SessionActionsMenu(actions: actions)
                } label: {
                    Label(L("More"), systemImage: "ellipsis.circle")
                }
                .help(L("More"))
                .accessibilityIdentifier("toolbar.more")
                Button(L("Move to Trash"), systemImage: "trash", action: actions.trash)
                    .help(L("Move to Trash"))
                    .disabled(actions.isLive)
                    .accessibilityIdentifier("toolbar.trash")
            }
        }
    }

    private func actions(for id: UUID) -> SessionActions {
        SessionActions(
            reveal: { Task { await library.reveal(id) } },
            retranscribe: { Task { await library.retry(id, from: .transcribe) } },
            summarize: { Task { await library.retry(id, from: .summarize) } },
            runHook: { Task { await library.retry(id, from: .hook) } },
            rename: {
                renameText = library.items.first { $0.id == id }?.title ?? ""
                renaming = id
            },
            trash: { trashing = id },
            hookConfigured: model.settings.value.hookPath != nil,
            isLive: library.liveSessionID == id)
    }

    private func loadDetail() async {
        guard let id = library.selection else {
            detail = nil
            player.load(remote: nil, mic: nil)
            return
        }
        let loaded = await library.detail(for: id)
        let audioChanged = loaded?.remoteAudio != detail?.remoteAudio || loaded?.micAudio != detail?.micAudio
            || loaded?.manifest.id != detail?.manifest.id
        detail = loaded
        if audioChanged { player.load(remote: loaded?.remoteAudio, mic: loaded?.micAudio) }
    }

    private func commitRename() {
        guard let id = renaming else { return }
        renaming = nil
        let title = renameText
        // Saving the automatic title unchanged would pin it, and a later
        // summary title could no longer replace it.
        if let manifest = library.manifests.first(where: { $0.id == id }),
           !SessionPresentation.renameChangesTitle(manifest, to: title,
                                                   current: library.items.first { $0.id == id }?.title) {
            return
        }
        Task {
            do { try await library.rename(id, to: title) } catch { actionError = error.localizedDescription }
        }
    }

    private func commitTrash() {
        guard let id = trashing else { return }
        trashing = nil
        // Recording started on it while the dialog was open: keep the audio.
        guard library.liveSessionID != id else { return }
        if library.selection == id { library.selection = nil }
        Task {
            do { try await library.trash(id) } catch { actionError = error.localizedDescription }
        }
    }
}

/// Rename sheet: one field, Cancel / Rename. Empty restores the automatic title.
struct RenameSheet: View {
    @Binding var text: String
    let cancel: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Rename Recording"))
                .font(.headline)
            TextField(L("Title"), text: $text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .onSubmit(save)
                .accessibilityIdentifier("rename.field")
            Text(L("Leave empty to use the summary's title."))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("Cancel"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("rename.cancel")
                Button(L("Rename"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("rename.save")
            }
        }
        .padding(20)
    }
}

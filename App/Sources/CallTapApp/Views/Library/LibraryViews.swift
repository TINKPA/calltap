import CallTapCore
import Recording
import SwiftUI

/// The Library window: sessions in a sidebar, the selected one in detail,
/// like Voice Memos.
struct LibraryView<Detail: View>: View {
    let items: [SessionListItem]
    @Binding var selection: UUID?
    @Binding var search: String
    var hasLoaded = true
    var loadError: String?
    let rowActions: (UUID) -> SessionActions
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
        } detail: {
            detail()
        }
        .searchable(text: $search, placement: .sidebar, prompt: Text(L("Search")))
    }

    private var filtered: [SessionListItem] { LibrarySearch.filter(items, query: search) }

    @ViewBuilder
    private var sidebar: some View {
        List(selection: $selection) {
            ForEach(filtered) { item in
                SessionRow(item: item)
                    .tag(item.id)
                    .contextMenu { SessionActionsMenu(actions: rowActions(item.id)) }
                    .accessibilityContainer("library.row.\(item.id.uuidString)")
            }
        }
        .listStyle(.sidebar)
        .accessibilityIdentifier("library.list")
        .overlay {
            if let loadError {
                ContentUnavailableView(L("Can't Read the Library"), systemImage: "exclamationmark.triangle",
                                       description: Text(loadError))
                    .accessibilityContainer("library.loadError")
            } else if hasLoaded && items.isEmpty {
                ContentUnavailableView(L("No Recordings"), systemImage: "waveform",
                                       description: Text(L("Calls you record appear here.")))
                    .accessibilityContainer("library.empty")
            } else if !search.isEmpty && filtered.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }
}

/// Search over what the sidebar shows: title, app name and tags-free fields.
enum LibrarySearch {
    static func filter(_ items: [SessionListItem], query: String) -> [SessionListItem] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.app.localizedCaseInsensitiveContains(q)
        }
    }
}

/// A sidebar row: app icon, title, date and length, state and warnings.
struct SessionRow: View {
    let item: SessionListItem

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(bundleID: item.bundleID, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(Formatters.listDate(item.startedAt))
                    if let d = item.duration {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(Formatters.duration(d))
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !item.warnings.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(item.warnings.map(\.message).joined(separator: "\n"))
                    .accessibilityLabel(L("Warning"))
            }
            ProcessingBadge(state: item.processing, compact: true)
        }
        .padding(.vertical, 3)
    }
}

/// The per-session commands, shared by the context menu and the toolbar.
struct SessionActions {
    var reveal: () -> Void = {}
    var retranscribe: () -> Void = {}
    var summarize: () -> Void = {}
    var runHook: () -> Void = {}
    var rename: () -> Void = {}
    var trash: () -> Void = {}
    var hookConfigured = true
    /// The session is being recorded: its audio is still open, so it can be
    /// renamed or revealed but not processed or trashed until it ends.
    var isLive = false
}

struct SessionActionsMenu: View {
    let actions: SessionActions

    var body: some View {
        Button(L("Show in Finder"), systemImage: "folder", action: actions.reveal)
            .accessibilityIdentifier("session.reveal")
        Button(L("Rename…"), systemImage: "pencil", action: actions.rename)
            .accessibilityIdentifier("session.rename")
        Divider()
        Button(L("Transcribe Again"), systemImage: "captions.bubble", action: actions.retranscribe)
            .disabled(actions.isLive)
            .accessibilityIdentifier("session.retranscribe")
        Button(L("Summarize Again"), systemImage: "text.alignleft", action: actions.summarize)
            .disabled(actions.isLive)
            .accessibilityIdentifier("session.summarize")
        Button(L("Run Hook Again"), systemImage: "terminal", action: actions.runHook)
            .disabled(actions.isLive || !actions.hookConfigured)
            .accessibilityIdentifier("session.runHook")
        Divider()
        Button(L("Move to Trash"), systemImage: "trash", role: .destructive, action: actions.trash)
            .disabled(actions.isLive)
            .accessibilityIdentifier("session.trash")
    }
}

/// The player's state as plain values.
struct PlayerState {
    var isPlaying = false
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var available: Set<TwoTrackPlayer.Track> = [.remote, .mic]
    var muted: Set<TwoTrackPlayer.Track> = []
    var solo: TwoTrackPlayer.Track?
    var error: String?
}

struct PlayerActions {
    var togglePlay: () -> Void = {}
    /// Scrubber: moves the position, keeps playing or paused as it was.
    var seek: (TimeInterval) -> Void = { _ in }
    /// Transcript line: moves there and plays.
    var playFrom: (TimeInterval) -> Void = { _ in }
    var toggleMute: (TwoTrackPlayer.Track) -> Void = { _ in }
    var toggleSolo: (TwoTrackPlayer.Track) -> Void = { _ in }
}

/// The selected session: header, player, summary, transcript.
struct SessionDetailView: View {
    let item: SessionListItem
    let detail: SessionDetail
    let player: PlayerState
    let playerActions: PlayerActions
    /// "Transcribe Again" next to a failed transcript.
    var retranscribe: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                TwoTrackPlayerView(state: player, actions: playerActions)
                if let summary = detail.summary, !summary.sections.isEmpty {
                    SummaryCard(summary: summary)
                } else {
                    artifactNote(detail.manifest.summary)
                }
                transcriptSection
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("library.detail")
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AppIconView(bundleID: item.bundleID, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("detail.title")
                HStack(spacing: 6) {
                    Text(item.app)
                    Text(verbatim: "·").accessibilityHidden(true)
                    Text(item.startedAt.formatted(date: .long, time: .shortened))
                    if let d = item.duration {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(Formatters.duration(d))
                    }
                }
                .foregroundStyle(.secondary)
                if let device = SessionPresentation.inputDevice(detail.manifest) {
                    Label(L("Microphone: \(device)"), systemImage: "mic")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .accessibilityCombined("detail.inputDevice")
                }
                ProcessingBadge(state: item.processing)
                    .padding(.top, 2)
                ForEach(item.warnings, id: \.self) { warning in
                    Label {
                        Text(warning.message).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.callout)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func artifactNote(_ status: ArtifactStatus) -> some View {
        switch status {
        case .unavailable(let reason):
            Label(reason, systemImage: "info.circle")
                .foregroundStyle(.secondary)
        case .pending, .done, .failed:
            // A failed summary is already listed under the header's warnings.
            EmptyView()
        }
    }

    @ViewBuilder
    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Transcript"))
                .font(.headline)
            if let transcript = detail.transcript, !transcript.lines.isEmpty {
                TranscriptView(transcript: transcript,
                               activeLine: player.isPlaying || player.currentTime > 0
                                   ? transcript.lineID(at: player.currentTime) : nil,
                               seek: playerActions.playFrom)
            } else {
                switch detail.manifest.transcript {
                case .failed(let message):
                    VStack(alignment: .leading, spacing: 10) {
                        Label {
                            Text(L("Transcription failed: \(message)"))
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityCombined("detail.transcriptFailed")
                        Button(L("Transcribe Again"), action: retranscribe)
                            .accessibilityIdentifier("detail.retranscribe")
                    }
                case .unavailable(let reason):
                    Label(reason, systemImage: "info.circle").foregroundStyle(.secondary)
                case .done:
                    Label(L("No speech was recognized."), systemImage: "info.circle").foregroundStyle(.secondary)
                default:
                    Text(item.processing.isBusy ? item.processing.label : L("No transcript yet."))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Play/pause, a scrubber, and mute/solo for each track, both in sync.
struct TwoTrackPlayerView: View {
    let state: PlayerState
    let actions: PlayerActions
    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button(action: actions.togglePlay) {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(state.available.isEmpty)
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(state.isPlaying ? L("Pause") : L("Play"))
                .accessibilityIdentifier("player.playPause")
                Text(Formatters.clock(scrubbing ?? state.currentTime))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                Slider(value: Binding(get: { scrubbing ?? state.currentTime },
                                      set: { scrubbing = $0 }),
                       in: 0...max(state.duration, 0.1)) { editing in
                    if !editing, let value = scrubbing {
                        actions.seek(value)
                        scrubbing = nil
                    }
                }
                .controlSize(.small)
                .disabled(state.available.isEmpty)
                .accessibilityLabel(L("Position"))
                .accessibilityIdentifier("player.scrubber")
                Text(Formatters.clock(state.duration))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .leading)
            }
            HStack(spacing: 24) {
                ForEach(TwoTrackPlayer.Track.allCases, id: \.self) { track in
                    trackControls(track)
                }
                Spacer()
            }
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if state.available.isEmpty {
                Text(L("No audio files in this session folder."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityContainer("player")
    }

    private func trackControls(_ track: TwoTrackPlayer.Track) -> some View {
        let enabled = state.available.contains(track)
        let audible = TwoTrackPlayer.isAudible(track, muted: state.muted, solo: state.solo)
        return HStack(spacing: 6) {
            Image(systemName: audible && enabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .foregroundStyle(.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(track.label)
                .padding(.trailing, 2)
            Toggle(isOn: Binding(get: { state.muted.contains(track) }, set: { _ in actions.toggleMute(track) })) {
                Text(verbatim: "M")
            }
            .toggleStyle(.button)
            .help(L("Mute"))
            .accessibilityLabel(L("Mute \(track.label)"))
            .accessibilityIdentifier("player.mute.\(track.rawValue)")
            Toggle(isOn: Binding(get: { state.solo == track }, set: { _ in actions.toggleSolo(track) })) {
                Text(verbatim: "S")
            }
            .toggleStyle(.button)
            .help(L("Solo"))
            .accessibilityLabel(L("Solo \(track.label)"))
            .accessibilityIdentifier("player.solo.\(track.rawValue)")
        }
        .controlSize(.small)
        .disabled(!enabled)
    }
}

/// The summary: title, key points and action items.
struct SummaryCard: View {
    let summary: SummaryDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L("Summary"), systemImage: "sparkles")
                .font(.headline)
            if let title = summary.title {
                Text(title).font(.title3.weight(.medium))
            }
            ForEach(summary.sections) { section in
                VStack(alignment: .leading, spacing: 5) {
                    if let heading = section.heading {
                        Text(heading)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(section.items, id: \.self) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: Self.symbol(item))
                                .font(.system(size: item.done == nil ? 5 : 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 12)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                                .accessibilityHidden(true)
                            Text(item.text)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .accessibilityLabel(Self.spoken(item))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityContainer("detail.summary")
    }

    /// Action items say whether they are done; the box itself is decoration.
    static func spoken(_ item: SummaryDocument.Item) -> String {
        switch item.done {
        case nil: item.text
        case false?: L("To do: \(item.text)")
        case true?: L("Done: \(item.text)")
        }
    }

    static func symbol(_ item: SummaryDocument.Item) -> String {
        switch item.done {
        case nil: "circle.fill"
        case false?: "square"
        case true?: "checkmark.square"
        }
    }
}

/// The two-speaker transcript; click a line to play from there.
struct TranscriptView: View {
    let transcript: TranscriptDocument
    let activeLine: Int?
    let seek: (TimeInterval) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(transcript.lines) { line in
                Button { seek(line.start) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(TranscriptDocument.timestamp(line.start))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 52, alignment: .trailing)
                        Text(line.speaker == .me ? L("Me") : L("Them"))
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(line.speaker == .me ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                            .frame(width: 48, alignment: .leading)
                        Text(line.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                    .background {
                        if line.id == activeLine {
                            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary)
                        }
                    }
                }
                .buttonStyle(.plain)
                .id(line.id)
                .help(L("Play from here"))
                .accessibilityLabel(L("\(line.speaker == .me ? L("Me") : L("Them")) at \(TranscriptDocument.timestamp(line.start)): \(line.text)"))
                .accessibilityIdentifier("transcript.line.\(line.id)")
            }
        }
        .accessibilityContainer("detail.transcript")
    }
}

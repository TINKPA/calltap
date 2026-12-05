import CallTapCore
import Recording
import SwiftUI

/// Everything the menu shows, as plain values (so it can be snapshotted).
struct MenuBarState {
    var status: LiveStatus
    /// The "Detect calls" switch; nil derives it from `status` (snapshots).
    var detectionOn: Bool?
    var remoteDB: Double = -120
    var micDB: Double = -120
    var mode: SessionController.Mode = .ask
    var recordable: [CallTarget] = []
    /// Required permissions that are missing.
    var missing: [PermissionItem] = []
    var healthWarning: String?
    var lastError: String?
    /// Welcome not finished: nothing is detected until it is (consent first).
    var setupPending = false
    var recent: [SessionListItem] = []
    var now = Date()

    /// Detection can be off while a recording runs, so the switch does not
    /// follow the status alone.
    var isDetecting: Bool { detectionOn ?? (status != .paused) }
}

/// What the menu's controls do.
struct MenuBarActions {
    var keep: () -> Void = {}
    var discard: () -> Void = {}
    var neverForApp: () -> Void = {}
    var record: (CallTarget) -> Void = { _ in }
    var stop: () -> Void = {}
    var setDetection: (Bool) -> Void = { _ in }
    var openPermissions: () -> Void = {}
    var openOnboarding: () -> Void = {}
    var openSession: (UUID) -> Void = { _ in }
    var openLibrary: () -> Void = {}
    var openSettings: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var quit: () -> Void = {}
}

/// The menu bar extra's window, laid out like the Wi-Fi and Bluetooth menus:
/// a title row with a switch, the live state, then plain menu items.
struct MenuBarView: View {
    let state: MenuBarState
    let actions: MenuBarActions
    @State private var showRecordList: Bool

    init(state: MenuBarState, actions: MenuBarActions, recordListExpanded: Bool = false) {
        self.state = state
        self.actions = actions
        _showRecordList = State(initialValue: recordListExpanded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            statusBlock
            if case .pending = state.status { askChoice }
            if case .detected(let target) = state.status { detectedChoice(target) }
            warnings
            Divider().padding(.vertical, 4)
            recordControls
            if !state.recent.isEmpty {
                Divider().padding(.vertical, 4)
                MenuSectionHeader(title: L("Recent"))
                ForEach(state.recent) { item in
                    Button { actions.openSession(item.id) } label: { RecentSessionRow(item: item) }
                        .buttonStyle(MenuItemButtonStyle())
                        .accessibilityIdentifier("menu.recent.\(item.id.uuidString)")
                }
            }
            Divider().padding(.vertical, 4)
            menuItem(L("Open Library"), id: "menu.openLibrary", action: actions.openLibrary)
            menuItem(L("Settings…"), id: "menu.settings", action: actions.openSettings)
            menuItem(L("Check for Updates…"), id: "menu.checkForUpdates", action: actions.checkForUpdates)
            Divider().padding(.vertical, 4)
            menuItem(L("Quit CallTap"), id: "menu.quit", action: actions.quit)
        }
        .padding(6)
        .frame(width: 300)
    }

    private var header: some View {
        HStack {
            Text(verbatim: "CallTap")
                .font(.headline)
            Spacer()
            Toggle(L("Detect calls"), isOn: Binding(get: { state.isDetecting },
                                                   set: { actions.setDetection($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .help(state.isDetecting ? L("Pause detection") : L("Resume detection"))
                .accessibilityLabel(L("Detect calls"))
                .accessibilityIdentifier("menu.detectionToggle")
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var statusBlock: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: state.status.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(state.status.isRecording ? .white : .secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(state.status.isRecording ? AnyShapeStyle(Color.red)
                                                                   : AnyShapeStyle(.quaternary)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(state.status.title)
                        .lineLimit(1)
                    if let start = state.status.startedAt {
                        Text(verbatim: "·")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(Formatters.clock(state.now.timeIntervalSince(start)))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("menu.timer")
                    }
                }
                .font(.body.weight(.medium))
                if state.status.isRecording {
                    LevelMeter(label: L("Them"), db: state.remoteDB)
                        .accessibilityIdentifier("menu.meter.remote")
                    LevelMeter(label: L("Me"), db: state.micDB)
                        .accessibilityIdentifier("menu.meter.mic")
                } else {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .accessibilityContainer("menu.status")
    }

    private var subtitle: String {
        switch state.status {
        case .paused: L("CallTap will not record until you turn detection back on.")
        case .finishing: L("Closing the audio files.")
        default:
            switch state.mode {
            case .ask: L("Records calls and asks whether to keep them.")
            case .auto: L("Records calls automatically.")
            case .manual: L("Shows calls; you start recording.")
            }
        }
    }

    private var askChoice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Keep this recording?"))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Button(L("Keep"), action: actions.keep)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("menu.keep")
                Button(L("Don't Record"), action: actions.discard)
                    .accessibilityIdentifier("menu.discard")
                Button(L("Never for This App"), action: actions.neverForApp)
                    .accessibilityIdentifier("menu.never")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
    }

    private func detectedChoice(_ target: CallTarget) -> some View {
        Button { actions.record(target) } label: {
            Label(L("Record"), systemImage: "record.circle")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .accessibilityIdentifier("menu.recordDetected")
    }

    @ViewBuilder
    private var warnings: some View {
        if state.setupPending || !state.missing.isEmpty || state.healthWarning != nil || state.lastError != nil {
            VStack(alignment: .leading, spacing: 0) {
                if state.setupPending {
                    Button(action: actions.openOnboarding) {
                        warningLabel(L("Calls are not detected until you finish setup."))
                    }
                    .buttonStyle(MenuItemButtonStyle())
                    .help(L("Open the Welcome window"))
                    .accessibilityIdentifier("menu.finishSetup")
                }
                ForEach(state.missing) { item in
                    Button(action: actions.openPermissions) {
                        warningLabel(L("\(item.title): \(StatusBadge.defaultLabel(item.status))"))
                    }
                    .buttonStyle(MenuItemButtonStyle())
                    .help(L("Open Settings › Permissions"))
                    .accessibilityIdentifier("menu.permissionWarning.\(item.id)")
                }
                if let warning = state.healthWarning {
                    Button(action: actions.openPermissions) { warningLabel(warning) }
                        .buttonStyle(MenuItemButtonStyle())
                        .accessibilityIdentifier("menu.healthWarning")
                }
                if let error = state.lastError {
                    warningLabel(error)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .accessibilityCombined("menu.lastError")
                }
            }
            .padding(.top, 6)
        }
    }

    private func warningLabel(_ text: String) -> some View {
        Label {
            Text(text).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.callout)
    }

    @ViewBuilder
    private var recordControls: some View {
        if state.status.isRecording {
            menuItem(L("Stop Recording"), symbol: "stop.circle", id: "menu.stop", action: actions.stop)
        } else {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { showRecordList.toggle() }
            } label: {
                HStack {
                    Label(L("Record…"), systemImage: "record.circle")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showRecordList ? 90 : 0))
                }
            }
            .buttonStyle(MenuItemButtonStyle())
            .disabled(state.status == .finishing)
            .accessibilityIdentifier("menu.record")
            if showRecordList {
                if state.recordable.isEmpty {
                    Text(L("No call app is using audio right now."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("menu.record.empty")
                } else {
                    ForEach(state.recordable, id: \.self) { target in
                        Button { actions.record(target) } label: {
                            HStack(spacing: 8) {
                                AppIconView(bundleID: target.bundleID, size: 16)
                                Text(target.appName)
                            }
                            .padding(.leading, 22)
                        }
                        .buttonStyle(MenuItemButtonStyle())
                        .accessibilityIdentifier("menu.record.\(target.catalogID)")
                    }
                }
            }
        }
    }

    private func menuItem(_ title: String, symbol: String? = nil, id: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(MenuItemButtonStyle())
        .accessibilityIdentifier(id)
    }
}

/// One of the last five sessions: icon, title, when and how long, and where
/// it is in processing.
struct RecentSessionRow: View {
    let item: SessionListItem

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(bundleID: item.bundleID, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                HStack(spacing: 4) {
                    Text(Formatters.listDate(item.startedAt))
                    if let d = item.duration {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(Formatters.duration(d))
                    }
                }
                .font(.caption)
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
    }
}

/// Processing state as an icon (compact) or icon + text.
struct ProcessingBadge: View {
    let state: ProcessingState
    var compact = false

    var body: some View {
        Group {
            if compact {
                image.help(state.label)
            } else {
                Label { Text(state.label) } icon: { image }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.label)
    }

    @ViewBuilder
    private var image: some View {
        switch state {
        case .recording: Image(systemName: state.symbol).foregroundStyle(.red)
        case .failed: Image(systemName: state.symbol).foregroundStyle(.red)
        case .working, .queued: ProgressView().controlSize(.mini)
        default: Image(systemName: state.symbol)
        }
    }
}

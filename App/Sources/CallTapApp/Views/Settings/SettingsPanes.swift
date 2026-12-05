import CallTapCore
import Detection
import Recording
import SwiftUI

// Settings panes. Each takes a binding to the settings value plus the plain
// values and closures it needs, so it renders the same with live models and
// with sample data in `--snapshot`.

/// General: start mode, library folder, minimum length, launch at login.
struct GeneralPane: View {
    @Binding var settings: CallTapSettings
    let launchAtLogin: PermissionItem?
    let setLaunchAtLogin: (Bool) -> Void
    let openLoginItems: () -> Void
    let chooseFolder: () -> Void
    let revealFolder: () -> Void
    /// The folder above is not the one in use yet: a call is being recorded
    /// into the old one, and the switch happens when it ends.
    var libraryChangePending = false

    var body: some View {
        Form {
            Section {
                Picker(L("When a call starts"), selection: $settings.startMode) {
                    Text(L("Record and ask")).tag(SessionController.Mode.ask)
                    Text(L("Record automatically")).tag(SessionController.Mode.auto)
                    Text(L("Only show a prompt")).tag(SessionController.Mode.manual)
                }
                .accessibilityIdentifier("general.startMode")
                Text(Self.modeExplanation(settings.startMode))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent(L("Keep recordings longer than")) {
                    Stepper(value: minKeep, in: 5...300, step: 5) {
                        Text(Formatters.duration(settings.minKeepSeconds)).monospacedDigit()
                    }
                    .accessibilityIdentifier("general.minKeep")
                }
                .help(L("Shorter recordings go to the Trash: they are usually not calls."))
            } header: {
                Text(L("Call recording"))
            }

            Section(L("Library")) {
                LabeledContent(L("Recordings folder")) {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill").foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text((settings.libraryPath as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("general.libraryPath")
                    }
                }
                HStack {
                    Spacer()
                    Button(L("Show in Finder"), action: revealFolder)
                        .accessibilityIdentifier("general.revealLibrary")
                    Button(L("Choose…"), action: chooseFolder)
                        .accessibilityIdentifier("general.chooseLibrary")
                }
                if libraryChangePending {
                    Label {
                        Text(L("CallTap switches to this folder when the call being recorded ends."))
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "info.circle.fill").foregroundStyle(.tint)
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityCombined("general.switchNotice")
                }
            }

            Section(L("Startup")) {
                Toggle(isOn: Binding(get: { Self.loginToggleOn(launchAtLogin) }, set: { setLaunchAtLogin($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Launch at login"))
                        if let detail = launchAtLogin?.detail {
                            Text(detail).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(launchAtLogin?.status == .unavailable)
                .accessibilityLabel(L("Launch at login"))
                .accessibilityIdentifier("general.launchAtLogin")
                if let item = launchAtLogin {
                    LabeledContent(L("Status")) {
                        StatusBadge(status: item.status, label: item.statusLabel)
                            .accessibilityIdentifier("general.launchAtLogin.status")
                    }
                    if item.status == .needsCheck {
                        HStack {
                            Spacer()
                            Button(L("Open Login Items Settings"), action: openLoginItems)
                                .accessibilityIdentifier("general.openLoginItems")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Both the stored settings value and the tuning carry the minimum; keep them equal.
    private var minKeep: Binding<Double> {
        Binding(get: { settings.minKeepSeconds },
                set: { settings.minKeepSeconds = $0; settings.tuning.minKeepSeconds = $0 })
    }

    /// The switch shows what macOS reports, not what was last requested.
    static func loginToggleOn(_ item: PermissionItem?) -> Bool {
        guard let item else { return false }
        return item.status == .allowed || item.status == .needsCheck
    }

    static func modeExplanation(_ mode: SessionController.Mode) -> String {
        switch mode {
        case .ask: L("Recording starts at once so no words are lost. A small panel asks whether to keep it; with no answer in 5 seconds it is kept.")
        case .auto: L("Every detected call is recorded and kept. A short notice appears when recording starts.")
        case .manual: L("Nothing is recorded until you press Record in the prompt or the menu.")
        }
    }
}

/// Apps: which call apps are watched, apps the user added, and the "never" list.
struct AppsPane: View {
    @Binding var settings: CallTapSettings
    let catalogApps: [AppCatalog.Entry]
    let addApp: () -> Void

    var body: some View {
        Form {
            Section {
                ForEach(catalogApps) { entry in
                    Toggle(isOn: enabled(entry.id)) { AppEntryLabel(entry: entry) }
                        .accessibilityLabel(entry.name)
                        .accessibilityIdentifier("apps.toggle.\(entry.id)")
                }
            } header: {
                Text(L("Call apps"))
            } footer: {
                FormFooter(L("CallTap only records apps on this list. Chat apps start when they play sound and use the microphone; meeting apps also start on the microphone alone."))
            }

            Section(L("Added by you")) {
                if settings.userApps.isEmpty {
                    Text(L("No apps added."))
                        .foregroundStyle(.secondary)
                }
                ForEach(settings.userApps) { entry in
                    HStack {
                        AppEntryLabel(entry: entry)
                        Spacer()
                        Button(L("Remove")) { UserApps.remove(entry.id, from: &settings) }
                            .accessibilityIdentifier("apps.remove.\(entry.id)")
                    }
                }
                HStack {
                    Spacer()
                    Button(L("Add App…"), action: addApp)
                        .accessibilityIdentifier("apps.add")
                }
            }

            if !settings.deniedApps.isEmpty {
                Section {
                    ForEach(settings.deniedApps.sorted(), id: \.self) { id in
                        HStack {
                            if let entry = (catalogApps + settings.userApps).first(where: { $0.id == id }) {
                                AppEntryLabel(entry: entry)
                            } else {
                                Text(id)
                            }
                            Spacer()
                            Button(L("Allow Again")) { settings.deniedApps.remove(id) }
                                .accessibilityIdentifier("apps.allow.\(id)")
                        }
                    }
                } header: {
                    Text(L("Never recorded"))
                } footer: {
                    FormFooter(L("“Never for This App” puts apps here."))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func enabled(_ id: String) -> Binding<Bool> {
        Binding(get: { !settings.deniedApps.contains(id) },
                set: { on in if on { settings.deniedApps.remove(id) } else { settings.deniedApps.insert(id) } })
    }
}

/// App icon, name and what kind of app it is.
struct AppEntryLabel: View {
    let entry: AppCatalog.Entry

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(bundleID: entry.bundleIDs.first ?? "", size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                Text(Self.kind(entry.kind))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func kind(_ kind: CallTarget.Kind) -> String {
        switch kind {
        case .app: L("Calls")
        case .meeting: L("Meetings")
        case .chat: L("Chat with calls")
        case .browser: L("Browser")
        }
    }
}

/// Browsers: hint sources and per-browser Automation state.
struct BrowsersPane: View {
    @Binding var settings: CallTapSettings
    let browserItems: [PermissionItem]
    let accessibilityItem: PermissionItem?
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $settings.browserAppleEventsHints) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Read tab addresses"))
                        Text(L("Asks each browser once, the first time it looks like a meeting. Tells Google Meet or Teams from a video."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(L("Read tab addresses"))
                .accessibilityIdentifier("browsers.appleEvents")
                Toggle(isOn: $settings.browserAccessibilityHints) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("Better browser detection"))
                        Text(L("Reads window titles with Accessibility. Covers Firefox too, but Accessibility is a broad permission."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(L("Better browser detection"))
                .accessibilityIdentifier("browsers.accessibility")
            } header: {
                Text(L("Meetings in the browser"))
            } footer: {
                FormFooter(L("Recording a browser records all of its tabs."))
            }

            Section(L("Automation")) {
                if browserItems.isEmpty {
                    Text(L("No supported browser is installed."))
                        .foregroundStyle(.secondary)
                }
                ForEach(browserItems) { item in
                    PermissionRow(item: item) { perform($0, item.kind) }
                }
            }
            if let accessibilityItem {
                Section(L("Accessibility")) {
                    PermissionRow(item: accessibilityItem) { perform($0, accessibilityItem.kind) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Transcription: on/off, language, model state and download.
struct TranscriptionPane: View {
    @Binding var settings: CallTapSettings
    let locales: [String]
    let modelItem: PermissionItem?
    let speechItem: PermissionItem?
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        Form {
            Section {
                Toggle(L("Transcribe recordings"), isOn: $settings.transcriptionEnabled)
                    .accessibilityIdentifier("transcription.enabled")
                    .accessibilityLabel(L("Transcribe recordings"))
                Picker(L("Language"), selection: $settings.transcriptionLocale) {
                    ForEach(Self.sortedLocales(locales, current: settings.transcriptionLocale), id: \.self) { id in
                        Text(PermissionCenter.languageName(id)).tag(id)
                    }
                }
                .disabled(!settings.transcriptionEnabled)
                .accessibilityIdentifier("transcription.language")
            } footer: {
                FormFooter(L("Transcription runs on this Mac; audio never leaves it. macOS cannot detect the spoken language, so choose the one your calls are in."))
            }
            if let modelItem {
                Section(L("Model")) {
                    PermissionRow(item: modelItem) { perform($0, modelItem.kind) }
                }
            }
            if let speechItem {
                Section(L("Permission")) {
                    PermissionRow(item: speechItem) { perform($0, speechItem.kind) }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Alphabetical by display name, with the current choice always present.
    static func sortedLocales(_ ids: [String], current: String) -> [String] {
        Set(ids + [current]).sorted {
            PermissionCenter.languageName($0).localizedStandardCompare(PermissionCenter.languageName($1))
                == .orderedAscending
        }
    }
}

/// Summary: on/off and Apple Intelligence availability.
struct SummaryPane: View {
    @Binding var settings: CallTapSettings
    let intelligenceItem: PermissionItem?
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        Form {
            Section {
                Toggle(L("Summarize transcripts"), isOn: $settings.summaryEnabled)
                    .accessibilityIdentifier("summary.enabled")
                    .accessibilityLabel(L("Summarize transcripts"))
            } footer: {
                FormFooter(L("Uses only the on-device model, never Private Cloud Compute. The summary's title names the recording unless you renamed it."))
            }
            if let intelligenceItem {
                Section(L("Availability")) {
                    PermissionRow(item: intelligenceItem) { perform($0, intelligenceItem.kind) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// The result of a hook test run, as shown in Settings › Hook.
enum HookTestState: Equatable {
    case idle
    case running
    case finished(HookStatus)
    case failed(String)
}

/// Hook: choose the script, test it, and see what it receives.
struct HookPane: View {
    let hookPath: String?
    let test: HookTestState
    let choose: () -> Void
    let remove: () -> Void
    let reveal: () -> Void
    let runTest: () -> Void

    var body: some View {
        Form {
            Section {
                LabeledContent(L("Script")) {
                    Text(hookPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? L("None"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(hookPath == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("hook.path")
                }
                HStack {
                    Spacer()
                    if hookPath != nil {
                        Button(L("Remove"), action: remove).accessibilityIdentifier("hook.remove")
                        Button(L("Show in Finder"), action: reveal).accessibilityIdentifier("hook.reveal")
                    }
                    Button(L("Choose…"), action: choose).accessibilityIdentifier("hook.choose")
                }
            } header: {
                Text(L("After each recording"))
            } footer: {
                FormFooter(L("Runs once the transcript and summary are done or have failed. Use it to copy files or log the call elsewhere."))
            }

            Section(L("Test")) {
                HStack {
                    Text(L("Runs the script on a sample session in a temporary folder."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if test == .running { ProgressView().controlSize(.small) }
                    Button(L("Test Run"), action: runTest)
                        .disabled(hookPath == nil || test == .running)
                        .accessibilityIdentifier("hook.testRun")
                }
                testResult
            }

            Section(L("What the script receives")) {
                LabeledContent(L("Working folder"), value: L("The session folder"))
                LabeledContent(L("Standard input"), value: "session.json")
                LabeledContent(L("Environment")) {
                    Text(PostSessionHookContract.environmentNames.joined(separator: "\n"))
                        .font(.callout.monospaced())
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                LabeledContent(L("Time limit"), value: Formatters.duration(PostSessionHookContract.timeout))
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var testResult: some View {
        switch test {
        case .idle, .running:
            EmptyView()
        case .failed(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityCombined("hook.result")
        case .finished(let status):
            VStack(alignment: .leading, spacing: 6) {
                let ok = !status.timedOut && status.exitCode == 0
                Label(Self.outcome(status), systemImage: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(ok ? .green : .red)
                if !status.stderrTail.isEmpty {
                    ScrollView {
                        Text(status.stderrTail)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 120)
                    .padding(8)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .accessibilityContainer("hook.result")
        }
    }

    static func outcome(_ s: HookStatus) -> String {
        let time = s.duration.formatted(.number.precision(.fractionLength(1)))
        if s.timedOut { return L("Timed out after \(time) s") }
        return L("Exit code \(String(s.exitCode ?? -1)) in \(time) s")
    }
}

/// Updates: automatic checks and Check Now (Sparkle).
struct UpdatesPane: View {
    let version: String
    let automaticChecks: Bool
    let lastCheck: Date?
    let error: String?
    let setAutomaticChecks: (Bool) -> Void
    let checkNow: () -> Void

    var body: some View {
        Form {
            Section {
                LabeledContent(L("Version"), value: version)
                    .accessibilityContainer("updates.version")
                Toggle(L("Check for updates automatically"),
                       isOn: Binding(get: { automaticChecks }, set: { setAutomaticChecks($0) }))
                    .accessibilityIdentifier("updates.automatic")
                LabeledContent(L("Last checked")) {
                    Text(lastCheck?.formatted(date: .abbreviated, time: .shortened) ?? L("Never"))
                }
                HStack {
                    Spacer()
                    Button(L("Check Now"), action: checkNow)
                        .accessibilityIdentifier("updates.checkNow")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                FormFooter(L("Checking for updates is the only time CallTap uses the network. Updates are signed and keep your permissions."))
            }
        }
        .formStyle(.grouped)
    }
}

/// Advanced: detection thresholds and troubleshooting.
struct AdvancedPane: View {
    @Binding var tuning: DetectorTuning
    /// The diagnostics archive is being written.
    var exporting = false
    var exportDiagnostics: () -> Void = {}
    var saveTrace: () -> Void = {}
    var importLegacy: () -> Void = {}
    var checkPermissions: () -> Void = {}
    var showOnboarding: () -> Void = {}

    var body: some View {
        Form {
            Section {
                field(L("Confirm a call after"), value: $tuning.startConfirm, range: 0.5...30, unit: L("s"), id: "startConfirm")
                field(L("Confirm a browser meeting after"), value: $tuning.browserStartConfirm, range: 0.5...60, unit: L("s"),
                      id: "browserStartConfirm")
                field(L("Stop after quiet for"), value: $tuning.idleLimit, range: 1...300, unit: L("s"), id: "idleLimit")
                field(L("Sound threshold"), value: $tuning.soundDB, range: -120...0, unit: "dBFS", id: "soundDB")
                field(L("Screen Sharing: discard if silent for"), value: $tuning.noRemoteSeconds, range: 10...3600, unit: L("s"),
                      id: "noRemoteSeconds")
                field(L("Screen Sharing: stop after silence of"), value: $tuning.remoteGoneSeconds, range: 10...86400, unit: L("s"),
                      id: "remoteGoneSeconds")
                HStack {
                    Spacer()
                    Button(L("Restore Defaults")) {
                        let minKeep = tuning.minKeepSeconds
                        tuning = .default
                        tuning.minKeepSeconds = minKeep
                    }
                    .disabled(Self.isDefault(tuning))
                    .accessibilityIdentifier("advanced.restoreDefaults")
                }
            } header: {
                Text(L("Detection"))
            } footer: {
                FormFooter(L("The defaults come from real calls. Change them only to fix a problem you can reproduce."))
            }

            Section {
                LabeledContent(L("Earlier recordings")) {
                    Button(L("Import Recordings from the Prototype…"), action: importLegacy)
                        .accessibilityIdentifier("advanced.importLegacy")
                }
            } header: {
                Text(L("Import"))
            } footer: {
                FormFooter(L("Adds recordings made by the command-line prototype to the Library. Their audio is not moved or changed."))
            }

            Section {
                LabeledContent(L("Permissions")) {
                    Button(L("Check Permissions"), action: checkPermissions)
                        .accessibilityIdentifier("advanced.checkPermissions")
                }
                LabeledContent(L("Diagnostics")) {
                    HStack(spacing: 8) {
                        if exporting {
                            ProgressView().controlSize(.small)
                                .accessibilityIdentifier("advanced.exportDiagnostics.progress")
                        }
                        Button(L("Export Diagnostics…"), action: exportDiagnostics)
                            .disabled(exporting)
                            .accessibilityIdentifier("advanced.exportDiagnostics")
                    }
                }
                LabeledContent(L("Call detection")) {
                    Button(L("Save Detection Trace…"), action: saveTrace)
                        .accessibilityIdentifier("advanced.saveTrace")
                }
                LabeledContent(L("Welcome")) {
                    Button(L("Show Welcome Again"), action: showOnboarding)
                        .accessibilityIdentifier("advanced.resetOnboarding")
                }
            } header: {
                Text(L("Troubleshooting"))
            } footer: {
                FormFooter(L("Attach the diagnostics archive or the detection trace to a bug report. Neither contains audio, transcripts or summaries."))
            }
        }
        .formStyle(.grouped)
    }

    /// Defaults ignoring the minimum length, which General owns.
    static func isDefault(_ t: DetectorTuning) -> Bool {
        var copy = t
        copy.minKeepSeconds = DetectorTuning.default.minKeepSeconds
        return copy == .default
    }

    /// A number outside `range` is pulled back to its nearest end when entered.
    private func field(_ title: String, value: Binding<Double>, range: ClosedRange<Double>,
                       unit: String, id: String) -> some View {
        let clamped = Binding<Double>(get: { value.wrappedValue },
                                      set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) })
        return LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: clamped, format: .number.precision(.fractionLength(0...1)))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 70)
                    .accessibilityIdentifier("advanced.\(id)")
                Text(unit)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .leading)
            }
        }
    }
}

/// A section footer, leading-aligned like System Settings' explanations.
struct FormFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

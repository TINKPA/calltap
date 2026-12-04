import SwiftUI

enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome, consent, microphone, systemAudio, notifications, library, transcription, done

    var identifier: String {
        switch self {
        case .welcome: "welcome"
        case .consent: "consent"
        case .microphone: "microphone"
        case .systemAudio: "systemAudio"
        case .notifications: "notifications"
        case .library: "library"
        case .transcription: "transcription"
        case .done: "done"
        }
    }
}

/// Everything the onboarding window shows, as plain values.
struct OnboardingState {
    var step: OnboardingStep = .welcome
    var consentAcknowledged = false
    var permissions: [PermissionItem] = []
    var lastSelfTest: SelfTestRecord?
    var selfTestRunning = false
    var libraryPath = ""
    var locale = "en-US"
    var locales: [String] = []
    var automaticUpdates = false

    func item(_ kind: PermissionKind) -> PermissionItem? { permissions.first { $0.kind == kind } }
}

struct OnboardingActions {
    var back: () -> Void = {}
    var next: () -> Void = {}
    var finish: () -> Void = {}
    var setConsent: (Bool) -> Void = { _ in }
    var perform: (PermissionAction, PermissionKind) -> Void = { _, _ in }
    var chooseFolder: () -> Void = {}
    var setLocale: (String) -> Void = { _ in }
    var setAutomaticUpdates: (Bool) -> Void = { _ in }
}

/// First-run setup, one topic per page, re-openable from Settings › Advanced.
struct OnboardingView: View {
    let state: OnboardingState
    let actions: OnboardingActions
    @State private var showingConsent = false


    var body: some View {
        VStack(spacing: 0) {
            page
                .accessibilityContainer("onboarding.\(state.step.identifier)")
                .padding(.horizontal, 48)
                .padding(.top, 36)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 600, height: 560)
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch state.step {
        case .welcome:
            OnboardingPage(symbol: "waveform.circle.fill", tint: .accentColor, title: L("Welcome to CallTap"),
                           message: L("CallTap notices when you are on a call and records both sides as separate tracks. Transcripts and summaries are made on this Mac; nothing is uploaded.")) {
                VStack(alignment: .leading, spacing: 14) {
                    feature("phone.badge.waveform.fill", L("Works with FaceTime, Zoom, Teams, WeChat, phone calls through your iPhone, and meetings in the browser."))
                    feature("person.2.wave.2.fill", L("Your side and theirs are kept apart, so the transcript knows who said what."))
                    feature("lock.fill", L("Everything stays in a folder you choose."))
                }
            }
        case .consent:
            OnboardingPage(symbol: "person.2.badge.key.fill", tint: .orange, title: L("Recording and consent"),
                           message: L("In many places everyone on a call must agree to be recorded. Tell the other people before you record, and follow the rules where you and they are. You are responsible for how you use CallTap.")) {
                VStack(alignment: .leading, spacing: 14) {
                    Button {
                        showingConsent = true
                    } label: {
                        Label(L("Read about recording consent"), systemImage: "doc.text")
                    }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("onboarding.consentLink")
                    .sheet(isPresented: $showingConsent) { ConsentSheet() }
                    Toggle(L("I understand"), isOn: Binding(get: { state.consentAcknowledged }, set: { actions.setConsent($0) }))
                        .toggleStyle(.checkbox)
                        .accessibilityIdentifier("onboarding.consentToggle")
                }
            }
        case .microphone:
            permissionPage(.microphone, symbol: "mic.fill", tint: .orange, title: L("Your microphone"),
                           message: L("CallTap records your side of the call from the microphone. It never changes your microphone's settings."))
        case .systemAudio:
            OnboardingPage(symbol: "speaker.wave.2.fill", tint: .red, title: L("The other side's audio"),
                           message: L("CallTap records the other side from the call app's sound. To be sure it works, CallTap plays a short quiet tone and checks that it can hear it. macOS asks for permission during the test.")) {
                SystemAudioTestCard(item: state.item(.systemAudio), record: state.lastSelfTest,
                                    running: state.selfTestRunning, perform: actions.perform)
            }
        case .notifications:
            permissionPage(.notifications, symbol: "bell.badge.fill", tint: .red, title: L("Notifications"),
                           message: L("CallTap can tell you when a transcript is ready or a recording needs attention. This is optional."))
        case .library:
            OnboardingPage(symbol: "folder.fill", tint: .blue, title: L("Where recordings go"),
                           message: L("Each call gets its own folder with the two audio tracks, the transcript and the summary. Choose any folder; a synced folder works too.")) {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text((state.libraryPath as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("onboarding.libraryPath")
                    Spacer()
                    Button(L("Choose…"), action: actions.chooseFolder)
                        .accessibilityIdentifier("onboarding.chooseFolder")
                }
                .padding(12)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        case .transcription:
            OnboardingPage(symbol: "captions.bubble.fill", tint: .indigo, title: L("Transcription"),
                           message: L("Choose the language your calls are in. Apple's speech model for it is downloaded once, only when you click Download.")) {
                VStack(alignment: .leading, spacing: 14) {
                    Picker(L("Language"), selection: Binding(get: { state.locale }, set: { actions.setLocale($0) })) {
                        ForEach(TranscriptionPane.sortedLocales(state.locales, current: state.locale), id: \.self) {
                            Text(PermissionCenter.languageName($0)).tag($0)
                        }
                    }
                    .accessibilityIdentifier("onboarding.language")
                    if let model = state.item(.speechModel) {
                        PermissionCard(item: model, perform: actions.perform)
                    }
                }
            }
        case .done:
            let missing = state.permissions.contains(where: \.blocksRecording)
            // Not "all set" while recording cannot work yet: say so in the title too.
            OnboardingPage(symbol: missing ? "exclamationmark.circle.fill" : "checkmark.circle.fill",
                           tint: missing ? .orange : .green,
                           title: missing ? L("Almost done") : L("You're all set"),
                           message: L("CallTap lives in the menu bar. It starts listening for calls now.")) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(state.permissions.filter { $0.requirement == .required }) { item in
                        HStack {
                            Text(item.title)
                            Spacer()
                            StatusBadge(status: item.status, label: item.statusLabel)
                        }
                        .accessibilityContainer("onboarding.summary.\(item.id)")
                    }
                    if missing {
                        Label(L("Recording will not work until the missing permissions are allowed. You can fix them any time in Settings › Permissions."),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider().padding(.vertical, 4)
                    Toggle(isOn: Binding(get: { state.automaticUpdates }, set: { actions.setAutomaticUpdates($0) })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("Check for updates automatically"))
                            Text(L("The only time CallTap uses the network."))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityLabel(L("Check for updates automatically"))
                    .accessibilityIdentifier("onboarding.automaticUpdates")
                }
            }
        }
    }

    private func permissionPage(_ kind: PermissionKind, symbol: String, tint: Color, title: String,
                                message: String) -> some View {
        OnboardingPage(symbol: symbol, tint: tint, title: title, message: message) {
            if let item = state.item(kind) { PermissionCard(item: item, perform: actions.perform) }
        }
    }

    private func feature(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(OnboardingStep.allCases, id: \.self) { step in
                    Circle()
                        .fill(step == state.step ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("Step \(String(state.step.rawValue + 1)) of \(String(OnboardingStep.allCases.count))"))
            Spacer()
            if state.step != .welcome {
                Button(L("Back"), action: actions.back)
                    .accessibilityIdentifier("onboarding.back")
            }
            if state.step == .done {
                Button(L("Done"), action: actions.finish)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("onboarding.finish")
            } else {
                Button(L("Continue"), action: actions.next)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.step == .consent && !state.consentAcknowledged)
                    .accessibilityIdentifier("onboarding.continue")
            }
        }
        .controlSize(.large)
    }
}

/// Icon, title, message and the page's own controls, centred like Apple's setup assistants.
struct OnboardingPage<Content: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 52, weight: .regular))
                .foregroundStyle(tint)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)
            Text(title)
                .font(.title.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            content()
                .frame(maxWidth: 440, alignment: .leading)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A permission on its own: name, state and the action, larger than a Settings row.
struct PermissionCard: View {
    let item: PermissionItem
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                PermissionIcon(item: item, size: 24)
                Text(item.title).font(.headline)
                Spacer()
                StatusBadge(status: item.status, label: item.statusLabel)
                    .accessibilityIdentifier("onboarding.\(item.id).status")
            }
            if let detail = item.detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.status == .downloading {
                DownloadProgressBar(fraction: item.progress)
                    .accessibilityIdentifier("onboarding.\(item.id).progress")
            }
            if !item.actions.isEmpty {
                HStack {
                    Spacer()
                    ForEach(item.actions, id: \.self) { action in
                        Button(PermissionRow.title(action, item: item)) { perform(action, item.kind) }
                            .accessibilityIdentifier("onboarding.\(item.id).\(PermissionRow.identifier(action))")
                    }
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// The System Audio self-test with an unmistakable pass / fail result.
struct SystemAudioTestCard: View {
    let item: PermissionItem?
    let record: SelfTestRecord?
    let running: Bool
    let perform: (PermissionAction, PermissionKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                resultIcon
                    .font(.system(size: 28))
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline)
                    Text(explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityCombined("onboarding.systemAudio.result")
            HStack {
                Spacer()
                if case .silent? = record?.outcome {
                    Button(L("Open System Settings")) { perform(.openSettings, .systemAudio) }
                        .accessibilityIdentifier("onboarding.systemAudio.openSettings")
                }
                Button(record == nil ? L("Run Test") : L("Run Test Again")) { perform(.runTest, .systemAudio) }
                    .disabled(running)
                    .accessibilityIdentifier("onboarding.systemAudio.runTest")
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var resultIcon: some View {
        if running {
            ProgressView().controlSize(.regular)
        } else {
            switch record?.outcome {
            case .passed?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .silent?: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            case .failed?: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case nil: Image(systemName: "speaker.wave.2.circle").foregroundStyle(.secondary)
            }
        }
    }

    private var headline: String {
        if running { return L("Testing…") }
        switch record?.outcome {
        case .passed?: return L("Test passed: CallTap can record system audio")
        case .silent?: return L("Test failed: only silence was recorded")
        case .failed?: return L("The test could not run")
        case nil:
            return item?.status == .allowed ? L("Allowed") : L("Not tested yet")
        }
    }

    private var explanation: String {
        if running { return L("Playing a quiet tone. If macOS asks, click Allow.") }
        switch record?.outcome {
        case .passed?: return L("The tone was heard. Calls will be recorded on both sides.")
        case .silent?:
            return L("Open System Settings › Privacy & Security › Screen & System Audio Recording, turn on CallTap under System Audio Recording Only, then run the test again.")
        case .failed(let message)?: return message
        case nil: return L("Takes about a second. You may hear a faint tone.")
        }
    }
}

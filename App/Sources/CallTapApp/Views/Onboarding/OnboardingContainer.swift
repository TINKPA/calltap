import AppKit
import Recording
import SwiftUI

/// Binds `OnboardingView` to the live models.
struct OnboardingContainer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: SettingsStore
    @ObservedObject var permissions: PermissionCenter
    @State private var step: OnboardingStep = .welcome
    @State private var consent = false
    @State private var locales = TranscriptionLocales.fallback
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        OnboardingView(state: state, actions: actions)
            .onAppear { permissions.beginLiveUpdates() }
            .onDisappear { permissions.endLiveUpdates() }
            .task { locales = await TranscriptionLocales.available() }
    }

    private var state: OnboardingState {
        OnboardingState(step: step, consentAcknowledged: consent, permissions: permissions.items,
                        lastSelfTest: permissions.lastSelfTest, selfTestRunning: permissions.selfTestRunning,
                        libraryPath: settings.value.libraryPath, locale: settings.value.transcriptionLocale,
                        locales: locales, automaticUpdates: settings.value.automaticUpdateChecks)
    }

    private var actions: OnboardingActions {
        OnboardingActions(
            back: { move(-1) },
            next: { move(1) },
            finish: {
                model.finishOnboarding()
                dismissWindow(id: WindowID.onboarding)
            },
            setConsent: { consent = $0 },
            perform: { action, kind in Task { await permissions.perform(action, on: kind) } },
            chooseFolder: chooseFolder,
            setLocale: { settings.value.transcriptionLocale = $0 },
            setAutomaticUpdates: { on in
                settings.value.automaticUpdateChecks = on
                model.updater.setAutomaticChecks(on)
            })
    }

    private func move(_ delta: Int) {
        guard let next = OnboardingStep(rawValue: step.rawValue + delta) else { return }
        withAnimation(.easeInOut(duration: 0.2)) { step = next }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Choose")
        panel.directoryURL = URL(fileURLWithPath: (settings.value.libraryPath as NSString).expandingTildeInPath)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.value.libraryPath = url.path
    }
}

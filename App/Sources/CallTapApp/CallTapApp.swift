import Recording
import SwiftUI

/// Process entry: `--snapshot <dir>` renders every screen to PNGs and exits
/// (self-verification, see App/UITEST.md); otherwise the menu bar app runs.
@main
enum Main {
    @MainActor static func main() {
        if let request = SnapshotRunner.Request(arguments: CommandLine.arguments) {
            SnapshotRunner.run(request)
            return
        }
        CallTapApp.main()
    }
}

/// The menu bar app: status item, Library, onboarding and Settings (§8).
struct CallTapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContainer(model: model, library: model.library, permissions: model.permissions)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
        .onChange(of: ObjectIdentifier(model), initial: true) { delegate.controller = model.controller }

        Window(L("CallTap Library"), id: WindowID.library) {
            LibraryContainer(model: model, library: model.library)
        }
        .defaultSize(width: 1000, height: 680)

        Window(L("Welcome to CallTap"), id: WindowID.onboarding) {
            OnboardingContainer(model: model, settings: model.settings, permissions: model.permissions)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        Settings {
            SettingsContainer(model: model, settings: model.settings, permissions: model.permissions,
                              updater: model.updater)
        }
    }
}

/// Quitting mid-call first closes the recording cleanly, so the session is
/// complete rather than left for crash recovery on the next launch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: SessionController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        switch controller.state {
        case .recording, .pending, .finishing:
            Task { @MainActor in
                await controller.stopAndWait()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        default:
            return .terminateNow
        }
    }
}

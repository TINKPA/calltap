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
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContainer(model: model, library: model.library, permissions: model.permissions)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)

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

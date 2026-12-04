import SwiftUI

/// Entry point. Phase 2 (App agent) builds the menu bar extra, prompt panel,
/// Library window, Settings and Onboarding described in docs/ARCHITECTURE.md §8.
@main
struct CallTapApp: App {
    var body: some Scene {
        MenuBarExtra("CallTap", systemImage: "phone.circle") {
            Button("Quit CallTap") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

import AppKit
import Recording
import SwiftUI

/// Binds `MenuBarView` to the live models.
struct MenuBarContainer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var library: LibraryModel
    @ObservedObject var permissions: PermissionCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            MenuBarView(state: state(now: context.date), actions: actions)
        }
        .onAppear {
            Task { await permissions.refresh() }
            Task { await library.reload() }
        }
    }

    private func state(now: Date) -> MenuBarState {
        let controller = model.controller
        return MenuBarState(
            status: LiveStatus(controller.state),
            detectionOn: model.detectionOn,
            remoteDB: controller.remoteLevel, micDB: controller.micLevel,
            mode: model.settings.value.startMode,
            // Paused detection still allows recording by hand.
            recordable: LiveStatus(controller.state).isQuiet ? controller.recordableApps() : [],
            missing: permissions.missingRequired,
            healthWarning: controller.healthWarning == .suspectNoPermission
                ? L("The other side is recording as silence. Check System Audio Recording.") : nil,
            lastError: controller.lastError,
            setupPending: !model.settings.value.onboardingCompleted,
            recent: Array(library.items.prefix(5)),
            now: now)
    }

    private var actions: MenuBarActions {
        let controller = model.controller
        return MenuBarActions(
            keep: { controller.keep() },
            discard: { controller.discard() },
            neverForApp: { controller.neverForApp() },
            record: { controller.startManually(target: $0) },
            stop: { controller.stop() },
            setDetection: { model.setDetection($0) },
            openPermissions: { dismiss(); model.showSettings(.permissions) },
            openOnboarding: { dismiss(); model.showOnboarding() },
            openSession: { id in dismiss(); model.library.selection = id; model.showLibrary() },
            openLibrary: { dismiss(); model.showLibrary() },
            openSettings: { dismiss(); model.showSettings() },
            checkForUpdates: { dismiss(); model.updater.checkForUpdates() },
            quit: { NSApplication.shared.terminate(nil) })
    }
}

/// The status item's icon: red while recording (§6.3: always visibly different).
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let status = LiveStatus(model.controller.state)
        Image(nsImage: Self.icon(status))
            .accessibilityLabel(status.title)
            .onAppear {
                model.openWindow = openWindow
                model.openSettings = openSettings
                model.start()
            }
    }

    /// Recording uses a non-template image so the red survives the menu bar's tinting.
    static func icon(_ status: LiveStatus) -> NSImage {
        let base = NSImage(systemSymbolName: status.symbol, accessibilityDescription: status.title) ?? NSImage()
        guard status.isRecording else {
            base.isTemplate = true
            return base
        }
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            .applying(.init(paletteColors: [.white, .systemRed]))
        let image = base.withSymbolConfiguration(config) ?? base
        image.isTemplate = false
        return image
    }
}

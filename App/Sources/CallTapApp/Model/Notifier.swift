import Foundation
import UserNotifications

/// Posts "transcript ready" notifications and opens the Library when one is
/// clicked. Silent when notifications are not allowed: the menu shows the
/// same state, so nothing is lost.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: (() -> Void)?

    /// `UNUserNotificationCenter.current()` raises when the process has no bundle ID.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    }

    override init() {
        super.init()
        center?.delegate = self
    }

    func sessionReady(_ item: SessionListItem) {
        guard let center else { return }
        Task {
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = item.processing == .summarized ? L("Summary ready") : L("Transcript ready")
            content.body = item.title
            try? await center.add(UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        await MainActor.run { onOpen?() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

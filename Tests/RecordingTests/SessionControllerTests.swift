import Detection
import Foundation
import Library
import Recording
import Testing

@MainActor @Test func controllerStartsIdle() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("calltap-rec-\(UUID().uuidString)")
    let store = SessionStore(root: root)
    let defaults = UserDefaults(suiteName: "calltap-tests-\(UUID().uuidString)")!
    let controller = SessionController(settings: SettingsStore(defaults: defaults), store: store,
                                       catalog: try AppCatalog.bundled(), monitor: AudioProcessMonitor(),
                                       queue: PostProcessingQueue(store: store, stateFile: root.appendingPathComponent("queue.json")))
    #expect(controller.state == .idle)
    #expect(controller.settings.value.startMode == .ask)
    #expect(SessionController.askTimeout == 5)
}

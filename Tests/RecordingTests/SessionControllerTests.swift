import Detection
import Foundation
import Library
import Recording
import Testing

@MainActor @Test func controllerStartsIdleInAskMode() throws {
    let controller = SessionController(store: SessionStore(root: FileManager.default.temporaryDirectory),
                                       catalog: try AppCatalog.bundled())
    #expect(controller.state == .idle)
    #expect(controller.mode == .ask)
    #expect(SessionController.askTimeout == 5)
}

import Foundation
import Hooks
import Testing

@Test func hookEnvironmentMatchesContract() {
    let id = UUID()
    let env = PostSessionHook.environment(sessionDir: URL(fileURLWithPath: "/tmp/s"), sessionID: id)
    #expect(env == ["CALLTAP_SESSION_DIR": "/tmp/s", "CALLTAP_SESSION_ID": id.uuidString,
                    "CALLTAP_EVENT": "session.finished"])
    #expect(PostSessionHook.timeoutSeconds == 120)
}

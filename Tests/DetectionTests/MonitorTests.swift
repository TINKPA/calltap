import CallTapCore
import Detection
import Foundation
import Testing

/// Read-only Core Audio and process-table checks against this Mac; no audio is captured and nothing prompts.
@Test func snapshotNowReadsTheProcessList() throws {
    let monitor = AudioProcessMonitor()
    monitor.hintSources = BrowserHintSources(appleEvents: false, accessibility: false)
    let snapshot = try monitor.snapshotNow()
    #expect(snapshot.time > 0)
    #expect(Set(snapshot.processes.map(\.objectID)).count == snapshot.processes.count)
    #expect(snapshot.processes.allSatisfy { $0.pid > 0 })
    #expect(snapshot.powerAssertions.keys.allSatisfy { pid in snapshot.processes.contains { $0.pid == pid || $0.parentPID == pid } })
    _ = try AudioProcessMonitor.currentProcesses()
}

@Test func monitorEmitsAndCanPauseAndResume() async throws {
    let monitor = AudioProcessMonitor()
    monitor.hintSources = BrowserHintSources(appleEvents: false, accessibility: false)
    try monitor.start()
    var iterator = monitor.snapshots.makeAsyncIterator()
    let first = await iterator.next()
    #expect(first != nil)
    monitor.stop()
    try monitor.start()
    let second = await iterator.next()
    #expect((second?.time ?? 0) >= (first?.time ?? 0))
    monitor.stop()
}

@Test func automationPermissionIsOnlyForKnownBrowsers() {
    #expect(AudioProcessMonitor.automationPermission(for: "com.example.not-a-browser") != .granted)
    #expect(AudioProcessMonitor.scriptableBrowsers.contains("com.apple.Safari"))
    #expect(!AudioProcessMonitor.scriptableBrowsers.contains("org.mozilla.firefox"))
}

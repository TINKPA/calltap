import CallTapCore
import Foundation
@testable import Library
import Testing

private func tempRoot() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("calltap-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func createListUpdate() async throws {
    let store = SessionStore(root: try tempRoot())
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    let a = try await store.create(app: "Zoom", bundleID: "us.zoom.xos",
                                   detection: DetectionInfo(mode: .auto, trigger: "output+mic"), startedAt: start)
    let b = try await store.create(app: "Zoom", bundleID: "us.zoom.xos",
                                   detection: DetectionInfo(mode: .auto, trigger: "output+mic"), startedAt: start)
    #expect(a.url != b.url, "same minute must not collide")
    try await store.update(a.id) { $0.userTitle = "Weekly sync" }
    let all = try await store.all()
    #expect(all.count == 2)
    #expect(all.first { $0.id == a.id }?.userTitle == "Weekly sync")
}

@Test func folderNamesAreSafe() {
    #expect(SessionStore.safeName("Feishu / Lark") == "Feishu - Lark")
    #expect(SessionStore.safeName("  ") == "Call")
}

@Test func compressionRefusesMismatchedDurations() {
    #expect(Compressor.durationsMatch(3600, 3600.4))
    #expect(Compressor.durationsMatch(3600, 3603))      // 0.1 % of an hour is 3.6 s
    #expect(!Compressor.durationsMatch(60, 61))
}

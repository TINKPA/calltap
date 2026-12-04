import CallTapCore
import Detection
import Foundation
import Testing

/// §10: one recorded (or synthesized) snapshot trace per real incident, replayed
/// through `CallDetector` and compared with the actions it must produce.
enum Fixtures {
    static let directory = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    /// Fixture name → what the incident was, from `Fixtures/index.json`.
    static let index: [String: String] = {
        let data = try! Data(contentsOf: directory.appendingPathComponent("index.json"))
        return try! JSONDecoder().decode([String: String].self, from: data)
    }()

    static func trace(_ name: String) throws -> [TraceEntry] {
        try DetectionTrace.read(directory.appendingPathComponent(name + ".jsonl"))
    }

    static func expected(_ name: String) throws -> [ReplayEvent] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".expected.json"))
        return try JSONDecoder().decode([ReplayEvent].self, from: data)
    }
}

@Test(arguments: Fixtures.index.keys.sorted())
func incidentReplaysAsExpected(_ name: String) throws {
    let events = DetectionTrace.replay(try Fixtures.trace(name), catalog: try AppCatalog.bundled())
    let expected = try Fixtures.expected(name)
    #expect(events == expected, "\(name): \(Fixtures.index[name] ?? "")\n got: \(events.map(\.description))")
}

/// Every incident §10 names has a fixture.
@Test func everySpecIncidentHasAFixture() {
    let required = [
        "facetime-mic-only", "wechat-voice-input", "wechat-call", "chrome-video-mic-elsewhere",
        "chrome-meet-webrtc", "safari-meet-webkit-gpu", "zoom-all-muted", "screen-sharing-12h",
        "screen-sharing-after-call", "permission-suspect-zero-remote", "teams-back-to-back",
        "app-restart-mid-call", "tone-blips-without-mic", "too-short-call",
    ]
    for name in required {
        #expect(Fixtures.index[name] != nil, "missing fixture \(name)")
        #expect(FileManager.default.fileExists(atPath: Fixtures.directory.appendingPathComponent(name + ".jsonl").path))
    }
}

/// Traces survive a write/read cycle and replay identically, so saved bug-report traces are faithful.
@Test func traceRoundTripsThroughJSONL() throws {
    let entries = try Fixtures.trace("permission-suspect-zero-remote")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("calltap-trace-\(UUID().uuidString).jsonl")
    defer { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
    try DetectionTrace.write(entries, to: url)
    let reread = try DetectionTrace.read(url)
    #expect(reread.count == entries.count)
    #expect(reread.last?.levels == entries.last?.levels)
    let catalog = try AppCatalog.bundled()
    #expect(DetectionTrace.replay(reread, catalog: catalog) == DetectionTrace.replay(entries, catalog: catalog))
}

/// Each trace line also decodes as a plain `AudioSnapshot` (what `calltap detect --replay` reads).
@Test func traceLinesAreSnapshots() throws {
    let text = try String(contentsOf: Fixtures.directory.appendingPathComponent("zoom-all-muted.jsonl"), encoding: .utf8)
    let first = try #require(text.split(separator: "\n").first)
    let snapshot = try JSONDecoder().decode(AudioSnapshot.self, from: Data(first.utf8))
    #expect(snapshot.time == 0)
}

@Test func bufferKeepsTheRecentWindowAndAttachesLevels() {
    var buffer = DetectionTraceBuffer(window: 10)
    for t in 0..<30 {
        buffer.record(LevelSample(time: Double(t), remoteDB: -120, micDB: -40))
        buffer.record(AudioSnapshot(time: Double(t), processes: []))
    }
    #expect(buffer.entries.first?.snapshot.time == 19)
    #expect(buffer.entries.last?.levels == [LevelSample(time: 29, remoteDB: -120, micDB: -40)])
}

@Test func aBadTraceLineIsNamed() throws {
    let good = try DetectionTrace.encode([TraceEntry(snapshot: AudioSnapshot(time: 1, processes: []))])
    do {
        _ = try DetectionTrace.decode(jsonl: good + "\n" + "{not json}\n")
        Issue.record("expected a LineError")
    } catch let error as DetectionTrace.LineError {
        #expect(error.line == 3)
    }
}

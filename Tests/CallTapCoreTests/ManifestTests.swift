import CallTapCore
import Foundation
import Testing

@Test func manifestRoundTrips() throws {
    var m = SessionManifest(app: "Zoom", bundleID: "us.zoom.xos",
                            startedAt: Date(timeIntervalSince1970: 1_780_000_000),
                            detection: DetectionInfo(mode: .ask, trigger: "micAloneStarts"))
    m.tracks = [TrackEntry(name: .remote, file: "remote.caf"), TrackEntry(name: .mic, file: "mic.caf", inputDevice: "MacBook Pro Microphone")]
    m.transcript = .done(file: "transcript.md", engine: "apple.speechtranscriber", locale: "zh-CN")
    m.summary = .unavailable(reason: "appleIntelligenceNotEnabled")
    let data = try SessionManifest.encoder.encode(m)
    #expect(try SessionManifest.decoder.decode(SessionManifest.self, from: data) == m)
}

@Test func manualClockAdvances() {
    let clock = ManualClock(10)
    clock.advance(by: 1.5)
    #expect(clock.now == 11.5)
}

@Test func identityIsSpelledOnce() {
    #expect(CallTapIdentity.devBundleID == "io.github.tinkpa.calltap.dev")
}

/// A manifest missing every key that has a default (older or hand-edited) still
/// loads, instead of the session disappearing from the Library.
@Test func sparseManifestDecodesWithDefaults() throws {
    let json = """
        {"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "startedAt": "2026-11-01T21:53:34Z",
         "tracks": [{"name": "remote", "file": "remote.m4a"}, {"name": "mic", "file": "mic.caf"}],
         "detection": {}}
        """
    let m = try SessionManifest.decoder.decode(SessionManifest.self, from: Data(json.utf8))
    #expect(m.schema == SessionManifest.currentSchema)
    #expect(m.app.isEmpty && m.tags.isEmpty && m.transcript == .pending && m.summary == .pending)
    #expect(m.tracks.map(\.codec) == [.aac, .caf])
    #expect(m.tracks.allSatisfy { $0.peakDB == -120 && $0.rebuilds == 0 })
    #expect(m.detection.healthFlags.isEmpty && m.detection.mode == .auto)
    // Written back, it carries every key again.
    let again = try SessionManifest.decoder.decode(SessionManifest.self, from: SessionManifest.encoder.encode(m))
    #expect(again == m)
}

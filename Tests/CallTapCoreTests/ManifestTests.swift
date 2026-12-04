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

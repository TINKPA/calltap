@testable import AudioCapture
import Testing

@Test func frameIndexFollowsHostTime() {
    let t0 = HostTime.now
    let writer = AlignedWriter(sampleRate: 48_000, channels: 2, t0: t0)
    #expect(writer.frameIndex(forHostTime: t0) == 0)
    // One second of host ticks later lands on frame 48 000.
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let oneSecond = UInt64(1_000_000_000) * UInt64(info.denom) / UInt64(info.numer)
    #expect(writer.frameIndex(forHostTime: t0 + oneSecond) == 48_000)
}

@Test func recordersAreStubbedNotCrashing() {
    #expect(throws: (any Error).self) {
        _ = try TrackRecorder.microphone(url: URL(fileURLWithPath: "/dev/null"), t0: 0)
    }
}

import Foundation

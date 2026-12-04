@testable import AudioCapture
import Foundation
import Testing

@Suite struct LevelTests {
    @Test func exactZeroIsMinus120() {
        #expect(Level.dBFS(peak: 0) == -120)
    }

    @Test func fullScaleIsZero() {
        #expect(Level.dBFS(peak: 1) == 0)
        #expect(abs(Level.dBFS(peak: 0.5) - -6.0206) < 0.001)
    }

    @Test func tinySignalIsNotMistakenForDigitalSilence() {
        #expect(Level.dBFS(peak: 1e-9) == -119)
    }

    @Test func peakIsLargestMagnitude() {
        let samples: [Float] = [0.1, -0.7, 0.3, 0]
        #expect(Level.peak(of: samples, count: samples.count) == 0.7)
        #expect(Level.peak(of: samples, count: 0) == 0)
        let zeros = [Float](repeating: 0, count: 1024)
        #expect(Level.peak(of: zeros, count: zeros.count) == 0)
    }
}

@Suite struct RateEstimatorTests {
    let t0: UInt64 = 5_000_000

    @Test func matchesTheDeliveredRate() throws {
        var estimator = RateEstimator()
        // 16 kHz delivered in 160-frame chunks every 10 ms.
        for i in 0...1000 {
            estimator.add(frames: 160, hostTime: t0 + ticks(Double(i) * 0.01))
        }
        let rate = try #require(estimator.measuredRate)
        #expect(abs(rate - 16_000) < 1)
        #expect(abs(estimator.span - 10) < 0.001)
    }

    @Test func needsHalfASecondBeforeAnswering() {
        var estimator = RateEstimator()
        estimator.add(frames: 480, hostTime: t0)
        estimator.add(frames: 480, hostTime: t0 + ticks(0.01))
        #expect(estimator.measuredRate == nil)
    }

    @Test func gapStartsANewWindow() throws {
        var estimator = RateEstimator()
        for i in 0..<100 { estimator.add(frames: 480, hostTime: t0 + ticks(Double(i) * 0.01)) }
        // IO paused for 2 s (rebuild): the pause must not read as a slow rate.
        let resume = t0 + ticks(3)
        for i in 0..<101 { estimator.add(frames: 480, hostTime: resume + ticks(Double(i) * 0.01)) }
        let rate = try #require(estimator.measuredRate)
        #expect(abs(rate - 48_000) < 1)
        #expect(abs(estimator.span - 1) < 0.001)
    }

    @Test func timeGoingBackwardsResets() {
        var estimator = RateEstimator()
        for i in 0..<100 { estimator.add(frames: 480, hostTime: t0 + ticks(Double(i) * 0.01)) }
        estimator.add(frames: 480, hostTime: t0)
        #expect(estimator.span == 0)
    }
}

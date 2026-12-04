import Foundation
import os

/// Injectable time source, so detection and timers are testable (§5.1).
public protocol Clock: Sendable {
    /// Monotonic seconds.
    var now: TimeInterval { get }
}

/// Monotonic wall clock that keeps counting across sleep.
public struct SystemClock: Clock {
    public init() {}
    public var now: TimeInterval {
        Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1_000_000_000
    }
}

/// A clock tests move by hand.
public final class ManualClock: Clock {
    private let state: OSAllocatedUnfairLock<TimeInterval>
    public init(_ start: TimeInterval = 0) { state = OSAllocatedUnfairLock(initialState: start) }
    public var now: TimeInterval { state.withLock { $0 } }
    public func advance(by seconds: TimeInterval) { state.withLock { $0 += seconds } }
}

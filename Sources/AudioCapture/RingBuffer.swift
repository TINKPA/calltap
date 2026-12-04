import Foundation

/// Single-producer, single-consumer buffer between the audio IO block and the
/// writer queue. The producer side must never allocate, lock or block (§3).
///
/// Phase 2: lock-free implementation over a preallocated `UnsafeMutableBufferPointer<Float>`
/// with atomic read/write indices, plus a side channel for each chunk's host time.
public final class RingBuffer: @unchecked Sendable {
    public let capacityFrames: Int
    public let channels: Int

    public init(capacityFrames: Int, channels: Int) {
        self.capacityFrames = capacityFrames
        self.channels = channels
    }
}

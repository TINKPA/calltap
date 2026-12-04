import CallTapCore
import Foundation

/// Live side of detection: Core Audio process-list listeners plus a 1 s
/// safety poll, Screen Sharing state, power assertions and browser hints,
/// emitted as one `AudioSnapshot` per evaluation (§5.3, §6).
public final class AudioProcessMonitor: @unchecked Sendable {
    public let snapshots: AsyncStream<AudioSnapshot>
    private let continuation: AsyncStream<AudioSnapshot>.Continuation
    private let clock: any Clock

    public init(clock: any Clock = SystemClock()) {
        self.clock = clock
        (snapshots, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    public func start() throws { throw NotImplemented("AudioProcessMonitor.start") }
    public func stop() { continuation.finish() }

    /// One snapshot right now, for `calltap list`.
    public func snapshotNow() throws -> AudioSnapshot { throw NotImplemented("AudioProcessMonitor.snapshotNow") }
}

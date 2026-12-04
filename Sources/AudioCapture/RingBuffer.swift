import CoreAudio
import Darwin
import Synchronization

/// Single-producer, single-consumer buffer between the audio IO block and the
/// writer queue. The producer side never allocates, locks, blocks or logs (§3).
///
/// Samples are stored interleaved Float32 in one preallocated block; each write
/// is one *chunk* whose host time and frame count go into a second preallocated
/// ring, the side channel the writer uses to place audio by time. A write that
/// does not fit is dropped whole and counted; the writer later sees the hole as
/// a host-time gap and fills it with silence, so alignment survives overload.
///
/// Positions are four monotonically increasing 64-bit counters (frames and
/// chunks, written and read). Each has exactly one writer, so plain
/// load-acquire / add-release is enough and wraparound never happens in
/// practice (2^63 frames is millions of years of audio). See
/// ``MonotonicCounter`` for how the counters stay lock-free on macOS 14.
public final class RingBuffer: @unchecked Sendable {
    /// Metadata of one chunk, as the consumer sees it.
    public struct Chunk: Sendable, Equatable {
        /// Host time of the chunk's first frame.
        public let hostTime: UInt64
        public let frames: Int
    }

    public let capacityFrames: Int
    public let channels: Int
    /// Most chunks that can wait in the ring at once.
    public let capacityChunks: Int

    private let samples: UnsafeMutablePointer<Float>
    private let chunkTimes: UnsafeMutablePointer<UInt64>
    private let chunkFrames: UnsafeMutablePointer<Int>

    private let framesWritten: any MonotonicCounter
    private let chunksWritten: any MonotonicCounter
    private let framesRead: any MonotonicCounter
    private let chunksRead: any MonotonicCounter
    private let dropped: any MonotonicCounter

    public convenience init(capacityFrames: Int, channels: Int) {
        self.init(capacityFrames: capacityFrames, channels: channels, capacityChunks: 4096)
    }

    public convenience init(capacityFrames: Int, channels: Int, capacityChunks: Int) {
        self.init(capacityFrames: capacityFrames, channels: channels, capacityChunks: capacityChunks,
                  counters: makeMonotonicCounter)
    }

    /// `counters` lets tests run the macOS 14 counter on a newer system.
    init(capacityFrames: Int, channels: Int, capacityChunks: Int,
         counters: () -> any MonotonicCounter) {
        precondition(capacityFrames > 0 && channels > 0 && capacityChunks > 0)
        self.capacityFrames = capacityFrames
        self.channels = channels
        self.capacityChunks = capacityChunks
        samples = .allocate(capacity: capacityFrames * channels)
        samples.initialize(repeating: 0, count: capacityFrames * channels)
        chunkTimes = .allocate(capacity: capacityChunks)
        chunkTimes.initialize(repeating: 0, count: capacityChunks)
        chunkFrames = .allocate(capacity: capacityChunks)
        chunkFrames.initialize(repeating: 0, count: capacityChunks)
        framesWritten = counters()
        chunksWritten = counters()
        framesRead = counters()
        chunksRead = counters()
        dropped = counters()
    }

    deinit {
        samples.deallocate()
        chunkTimes.deallocate()
        chunkFrames.deallocate()
    }

    // MARK: Producer (real-time safe)

    /// Frames the producer dropped because the ring was full.
    public var droppedFrames: Int64 { dropped.load() }
    /// Chunks published so far; the writer uses it as a liveness heartbeat.
    public var publishedChunks: Int64 { chunksWritten.load() }

    /// Copies `frames` interleaved frames from `source`. Real-time safe.
    /// Returns false (and counts the drop) when the chunk does not fit.
    @discardableResult
    public func write(interleaved source: UnsafePointer<Float>, frames: Int, hostTime: UInt64) -> Bool {
        guard let start = reserve(frames: frames) else { return false }
        let first = min(frames, capacityFrames - start)
        (samples + start * channels).update(from: source, count: first * channels)
        if first < frames {
            samples.update(from: source + first * channels, count: (frames - first) * channels)
        }
        publish(frames: frames, hostTime: hostTime)
        return true
    }

    /// Copies one IO cycle's buffers, starting at buffer `firstBuffer`, into
    /// `channels` interleaved channels. Buffers may be interleaved or not;
    /// channels beyond the ring's count are ignored, missing ones stay zero.
    /// Real-time safe.
    @discardableResult
    public func write(bufferList: UnsafePointer<AudioBufferList>, firstBuffer: Int = 0,
                      frames: Int, hostTime: UInt64) -> Bool {
        guard let start = reserve(frames: frames) else { return false }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        var channel = 0
        var index = firstBuffer
        while index < list.count, channel < channels {
            let buffer = list[index]
            let bufferChannels = Int(buffer.mNumberChannels)
            if let data = buffer.mData?.assumingMemoryBound(to: Float.self), bufferChannels > 0 {
                let available = Int(buffer.mDataByteSize) / (bufferChannels * MemoryLayout<Float>.size)
                let usable = min(frames, available)
                let take = min(bufferChannels, channels - channel)
                for frame in 0..<frames {
                    let slot = (start + frame) % capacityFrames * channels + channel
                    for k in 0..<take {
                        samples[slot + k] = frame < usable ? data[frame * bufferChannels + k] : 0
                    }
                }
            }
            channel += max(bufferChannels, 1)
            index += 1
        }
        if channel < channels {
            for frame in 0..<frames {
                let slot = (start + frame) % capacityFrames * channels
                for k in channel..<channels { samples[slot + k] = 0 }
            }
        }
        publish(frames: frames, hostTime: hostTime)
        return true
    }

    /// Ring slot of the next write, or nil (drop counted) when there is no room.
    private func reserve(frames: Int) -> Int? {
        let written = framesWritten.load()
        let freeFrames = capacityFrames - Int(written - framesRead.load())
        let freeChunks = capacityChunks - Int(chunksWritten.load() - chunksRead.load())
        guard frames > 0, frames <= freeFrames, freeChunks > 0 else {
            if frames > 0 { dropped.add(Int64(frames)) }
            return nil
        }
        return Int(written % Int64(capacityFrames))
    }

    private func publish(frames: Int, hostTime: UInt64) {
        let slot = Int(chunksWritten.load() % Int64(capacityChunks))
        chunkTimes[slot] = hostTime
        chunkFrames[slot] = frames
        framesWritten.add(Int64(frames))
        chunksWritten.add(1)   // release: makes samples and metadata visible
    }

    // MARK: Consumer (writer queue)

    /// The oldest unread chunk, without consuming it.
    public func peek() -> Chunk? {
        let read = chunksRead.load()
        guard chunksWritten.load() > read else { return nil }
        let slot = Int(read % Int64(capacityChunks))
        return Chunk(hostTime: chunkTimes[slot], frames: chunkFrames[slot])
    }

    /// Consumes the oldest chunk, copying its frames contiguously into
    /// `destination` (room for `capacity` frames). A chunk larger than
    /// `capacity` is truncated to it. Returns nil when the ring is empty.
    public func read(into destination: UnsafeMutablePointer<Float>, capacity: Int) -> Chunk? {
        guard let chunk = peek() else { return nil }
        let start = Int(framesRead.load() % Int64(capacityFrames))
        let count = min(chunk.frames, capacity)
        let first = min(count, capacityFrames - start)
        destination.update(from: samples + start * channels, count: first * channels)
        if first < count {
            (destination + first * channels).update(from: samples, count: (count - first) * channels)
        }
        framesRead.add(Int64(chunk.frames))
        chunksRead.add(1)
        return Chunk(hostTime: chunk.hostTime, frames: count)
    }
}

// MARK: - Lock-free counters

/// A 64-bit counter with one writer: `add` publishes with release semantics,
/// `load` reads with acquire semantics, neither ever blocks.
///
/// Why two implementations: `Synchronization.Atomic` is the right tool but
/// exists only from macOS 15, and the package targets 14.4 with no C target
/// (so no `<stdatomic.h>`). On 14.x the counter calls `OSAtomicAdd64Barrier`,
/// a full-barrier atomic add that libSystem has exported since 10.4 and still
/// ships; it is deprecated only in favour of C11 atomics, which Swift cannot
/// import. It is looked up once with `dlsym` at creation (never on the audio
/// thread), which also keeps the deprecation out of the build log.
protocol MonotonicCounter: AnyObject, Sendable {
    func load() -> Int64
    func add(_ delta: Int64)
}

func makeMonotonicCounter() -> any MonotonicCounter {
    if #available(macOS 15.0, *) { return StdlibCounter() }
    return BarrierCounter()
}

@available(macOS 15.0, *)
final class StdlibCounter: MonotonicCounter {
    private let value = Atomic<Int64>(0)
    func load() -> Int64 { value.load(ordering: .acquiring) }
    func add(_ delta: Int64) { value.wrappingAdd(delta, ordering: .releasing) }
}

final class BarrierCounter: MonotonicCounter, @unchecked Sendable {
    private typealias AtomicAdd = @convention(c) (Int64, UnsafeMutablePointer<Int64>) -> Int64
    private static let atomicAdd: AtomicAdd = {
        // RTLD_DEFAULT is ((void *)-2) on Darwin; the macro is not importable.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "OSAtomicAdd64Barrier") else {
            preconditionFailure("libSystem lacks OSAtomicAdd64Barrier")
        }
        return unsafeBitCast(symbol, to: AtomicAdd.self)
    }()

    private let storage: UnsafeMutablePointer<Int64>
    private let atomicAdd: AtomicAdd

    init() {
        storage = .allocate(capacity: 1)
        storage.initialize(to: 0)
        atomicAdd = Self.atomicAdd
    }

    deinit { storage.deallocate() }

    func load() -> Int64 { atomicAdd(0, storage) }
    func add(_ delta: Int64) { _ = atomicAdd(delta, storage) }
}

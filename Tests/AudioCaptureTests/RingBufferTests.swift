@testable import AudioCapture
import CoreAudio
import Foundation
import Testing

@Suite struct RingBufferTests {
    @Test func roundTripKeepsSamplesAndHostTime() {
        let ring = RingBuffer(capacityFrames: 16, channels: 2)
        let input: [Float] = [1, 2, 3, 4, 5, 6]
        #expect(ring.write(interleaved: input, frames: 3, hostTime: 42))
        #expect(ring.peek() == RingBuffer.Chunk(hostTime: 42, frames: 3))
        var out = [Float](repeating: 0, count: 6)
        let chunk = ring.read(into: &out, capacity: 3)
        #expect(chunk == RingBuffer.Chunk(hostTime: 42, frames: 3))
        #expect(out == input)
        #expect(ring.peek() == nil)
    }

    @Test(arguments: [false, true])
    func wraparoundPreservesOrder(legacyCounters: Bool) {
        let ring = makeRing(capacityFrames: 10, channels: 1, chunks: 4, legacy: legacyCounters)
        var out = [Float](repeating: 0, count: 10)
        var next: Float = 0
        var expected: Float = 0
        // Chunks of 3 into a 10-frame ring cross the end every few writes.
        for round in 0..<50 {
            let chunk = (0..<3).map { _ -> Float in defer { next += 1 }; return next }
            #expect(ring.write(interleaved: chunk, frames: 3, hostTime: UInt64(round)))
            let read = ring.read(into: &out, capacity: 10)
            #expect(read?.hostTime == UInt64(round))
            for i in 0..<3 {
                #expect(out[i] == expected)
                expected += 1
            }
        }
    }

    @Test func overflowDropsWholeChunkAndCounts() {
        let ring = RingBuffer(capacityFrames: 8, channels: 1, capacityChunks: 8)
        #expect(ring.write(interleaved: constantFrames(6, channels: 1), frames: 6, hostTime: 1))
        #expect(!ring.write(interleaved: constantFrames(3, channels: 1), frames: 3, hostTime: 2))
        #expect(ring.droppedFrames == 3)
        #expect(ring.write(interleaved: constantFrames(2, channels: 1), frames: 2, hostTime: 3))
        var out = [Float](repeating: 0, count: 8)
        #expect(ring.read(into: &out, capacity: 8)?.hostTime == 1)
        #expect(ring.read(into: &out, capacity: 8)?.hostTime == 3)
        #expect(ring.read(into: &out, capacity: 8) == nil)
    }

    @Test func runningOutOfChunkSlotsDrops() {
        let ring = RingBuffer(capacityFrames: 100, channels: 1, capacityChunks: 2)
        let one = constantFrames(1, channels: 1)
        #expect(ring.write(interleaved: one, frames: 1, hostTime: 1))
        #expect(ring.write(interleaved: one, frames: 1, hostTime: 2))
        #expect(!ring.write(interleaved: one, frames: 1, hostTime: 3))
        #expect(ring.droppedFrames == 1)
        #expect(ring.publishedChunks == 2)
    }

    @Test func emptyWritesAreIgnored() {
        let ring = RingBuffer(capacityFrames: 4, channels: 1)
        #expect(!ring.write(interleaved: [], frames: 0, hostTime: 1))
        #expect(ring.droppedFrames == 0)
        #expect(ring.peek() == nil)
    }

    @Test func nonInterleavedBufferListIsInterleaved() {
        let ring = RingBuffer(capacityFrames: 8, channels: 2)
        let left: [Float] = [1, 2, 3]
        let right: [Float] = [-1, -2, -3]
        withBufferList([(1, left), (1, right)]) { list in
            #expect(ring.write(bufferList: list, frames: 3, hostTime: 7))
        }
        var out = [Float](repeating: 0, count: 6)
        _ = ring.read(into: &out, capacity: 3)
        #expect(out == [1, -1, 2, -2, 3, -3])
    }

    @Test func firstBufferSkipsSubDeviceInputs() {
        // An aggregate whose clock device has its own mic lists that first.
        let ring = RingBuffer(capacityFrames: 8, channels: 2)
        let deviceMic: [Float] = [9, 9]
        let tap: [Float] = [1, 2, 3, 4]
        withBufferList([(1, deviceMic), (2, tap)]) { list in
            #expect(ring.write(bufferList: list, firstBuffer: 1, frames: 2, hostTime: 1))
        }
        var out = [Float](repeating: 0, count: 4)
        _ = ring.read(into: &out, capacity: 2)
        #expect(out == [1, 2, 3, 4])
    }

    @Test func extraChannelsAreDroppedAndMissingOnesZero() {
        let wide = RingBuffer(capacityFrames: 4, channels: 1)
        let stereo: [Float] = [1, 2, 3, 4]
        withBufferList([(2, stereo)]) { list in
            #expect(wide.write(bufferList: list, frames: 2, hostTime: 1))
        }
        var mono = [Float](repeating: 0, count: 2)
        _ = wide.read(into: &mono, capacity: 2)
        #expect(mono == [1, 3])

        let narrow = RingBuffer(capacityFrames: 4, channels: 2)
        let single: [Float] = [5, 6]
        withBufferList([(1, single)]) { list in
            #expect(narrow.write(bufferList: list, frames: 2, hostTime: 1))
        }
        var out = [Float](repeating: -1, count: 4)
        _ = narrow.read(into: &out, capacity: 2)
        #expect(out == [5, 0, 6, 0])
    }

    /// One producer thread and one consumer thread, as in production: every
    /// sample arrives once, in order, or is counted as dropped.
    @Test(arguments: [false, true])
    func concurrentProducerAndConsumerStayConsistent(legacyCounters: Bool) async {
        let ring = makeRing(capacityFrames: 512, channels: 1, chunks: 64, legacy: legacyCounters)
        let chunks = 20_000
        let chunkFrames = 37
        let producer = Thread {
            var buffer = [Float](repeating: 0, count: chunkFrames)
            for index in 0..<chunks {
                for i in 0..<chunkFrames { buffer[i] = Float(index * chunkFrames + i) }
                ring.write(interleaved: buffer, frames: chunkFrames, hostTime: UInt64(index))
            }
        }
        producer.start()

        var out = [Float](repeating: 0, count: 512)
        var received = 0
        var lastHost: UInt64?
        var ordered = true
        while true {
            if let chunk = ring.read(into: &out, capacity: 512) {
                let base = Float(Int(chunk.hostTime) * chunkFrames)
                if let lastHost, chunk.hostTime <= lastHost { ordered = false }
                for i in 0..<chunk.frames where out[i] != base + Float(i) { ordered = false }
                lastHost = chunk.hostTime
                received += chunk.frames
            } else if producer.isFinished && ring.peek() == nil {
                break
            } else {
                await Task.yield()
            }
        }
        #expect(ordered)
        #expect(Int64(received) + ring.droppedFrames == Int64(chunks * chunkFrames))
    }

    // MARK: Helpers

    private func makeRing(capacityFrames: Int, channels: Int, chunks: Int, legacy: Bool) -> RingBuffer {
        RingBuffer(capacityFrames: capacityFrames, channels: channels, capacityChunks: chunks,
                   counters: legacy ? { BarrierCounter() } : makeMonotonicCounter)
    }

    private func withBufferList(_ buffers: [(channels: Int, samples: [Float])],
                                _ body: (UnsafePointer<AudioBufferList>) -> Void) {
        let list = AudioBufferList.allocate(maximumBuffers: buffers.count)
        var storage: [UnsafeMutablePointer<Float>] = []
        defer {
            storage.forEach { $0.deallocate() }
            free(list.unsafeMutablePointer)
        }
        for (index, buffer) in buffers.enumerated() {
            let data = UnsafeMutablePointer<Float>.allocate(capacity: buffer.samples.count)
            data.initialize(from: buffer.samples, count: buffer.samples.count)
            storage.append(data)
            list[index] = AudioBuffer(mNumberChannels: UInt32(buffer.channels),
                                      mDataByteSize: UInt32(buffer.samples.count * MemoryLayout<Float>.size),
                                      mData: data)
        }
        body(list.unsafePointer)
    }
}

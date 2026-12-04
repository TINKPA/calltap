import CallTapCore
import CoreAudio
import Foundation
import os

/// Which audio objects the remote track taps. `resolve` re-reads them on every
/// rebuild, because apps restart helpers mid-call (§5.2).
public struct TapTargets: Sendable {
    public let objectIDs: [AudioObjectID]
    /// Used for `isProcessRestoreEnabled` on macOS 26+; never for browsers.
    public let bundleIDs: [String]
    public let resolve: @Sendable () -> [AudioObjectID]

    public init(objectIDs: [AudioObjectID], bundleIDs: [String],
                resolve: @escaping @Sendable () -> [AudioObjectID]) {
        self.objectIDs = objectIDs
        self.bundleIDs = bundleIDs
        self.resolve = resolve
    }
}

/// Summary of one finished track; copied into the manifest's `TrackEntry`.
public struct TrackStats: Sendable, Codable, Equatable {
    public var duration: Double
    public var filledSilenceSeconds: Double
    public var rebuilds: Int
    public var rebuildReasons: [RebuildReason]
    public var peakDB: Double
    /// Input devices the mic track recorded from, in order of first use
    /// (empty for the remote track). Goes into `TrackEntry.inputDevice`.
    public var inputDevices: [String] = []

    public init(duration: Double = 0, filledSilenceSeconds: Double = 0, rebuilds: Int = 0,
                rebuildReasons: [RebuildReason] = [], peakDB: Double = -120) {
        self.duration = duration
        self.filledSilenceSeconds = filledSilenceSeconds
        self.rebuilds = rebuilds
        self.rebuildReasons = rebuildReasons
        self.peakDB = peakDB
    }

    private enum CodingKeys: String, CodingKey {
        case duration, filledSilenceSeconds, rebuilds, rebuildReasons, peakDB, inputDevices
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duration = try c.decode(Double.self, forKey: .duration)
        filledSilenceSeconds = try c.decode(Double.self, forKey: .filledSilenceSeconds)
        rebuilds = try c.decode(Int.self, forKey: .rebuilds)
        rebuildReasons = try c.decode([RebuildReason].self, forKey: .rebuildReasons)
        peakDB = try c.decode(Double.self, forKey: .peakDB)
        inputDevices = try c.decodeIfPresent([String].self, forKey: .inputDevices) ?? []
    }
}

/// Records one track (remote or mic) into a CAF, aligned to a shared host time `t0`.
///
/// The IO block only copies samples into a `RingBuffer`. A private serial
/// queue drains it every 100 ms through `AlignedWriter` into the file, and once
/// a second feeds `CaptureHealthMonitor`, publishes `levels`, and acts on its
/// verdicts. Device events (default output, sample rate, stream format, target
/// restart) rebuild the source after a 0.5 s debounce; every rebuild is
/// checked by a write heartbeat 1.2 s later and retried up to 6 times.
///
/// Remote: a private process tap in a private aggregate device clocked by the
/// built-in output. Microphone: the HAL on the device `InputDeviceChooser`
/// picks, never voice processing, never a change to any device. Mic device
/// switches (default input changed, device gone, a safer device appeared) are
/// reported as `.rebuilt(.inputDeviceChanged)`; every device used is listed in
/// `TrackStats.inputDevices`.
public final class TrackRecorder: @unchecked Sendable {
    public enum Kind: Sendable { case remote(TapTargets), microphone }

    public let kind: Kind
    public let url: URL
    public let t0: UInt64

    /// Peak dBFS once per second; -120 means digital silence.
    public let levels: AsyncStream<Double>
    /// `.ok`, `.rebuilt(reason)`, `.suspectNoPermission`.
    public let health: AsyncStream<TrackHealth>

    private let core: RecorderCore

    private init(kind: Kind, url: URL, t0: UInt64, core: RecorderCore,
                 levels: AsyncStream<Double>, health: AsyncStream<TrackHealth>) {
        self.kind = kind
        self.url = url
        self.t0 = t0
        self.core = core
        self.levels = levels
        self.health = health
    }

    deinit { core.abandon() }

    /// Starts recording the targets' audio output. Throws if the first tap
    /// cannot be built (targets gone, Core Audio refused).
    public static func remote(targets: TapTargets, url: URL, t0: UInt64) throws -> TrackRecorder {
        try make(kind: .remote(targets), url: url, t0: t0)
    }

    /// Starts recording the microphone. Throws only if the file cannot be
    /// created; with no safe input device it records silence until one appears.
    public static func microphone(url: URL, t0: UInt64) throws -> TrackRecorder {
        try make(kind: .microphone, url: url, t0: t0)
    }

    private static func make(kind: Kind, url: URL, t0: UInt64) throws -> TrackRecorder {
        switch kind {
        case .remote(let targets):
            try make(kind: kind, url: url, t0: t0, tuning: .remote, fallback: (48_000, 2)) { queue, onChange, _ in
                ProcessTapSource(targets: targets, queue: queue, onChange: onChange)
            }
        case .microphone:
            // With no safe device yet, start at the rate built-in mics use.
            try make(kind: kind, url: url, t0: t0, tuning: .microphone, fallback: (48_000, 1)) { queue, onChange, used in
                InputDeviceSource(queue: queue, onChange: onChange, deviceUsed: used)
            }
        }
    }

    /// The seam tests use to drive a recorder from a synthetic source.
    static func make(kind: Kind, url: URL, t0: UInt64, tuning: CaptureHealthMonitor.Tuning,
                     fallback: (rate: Double, channels: Int),
                     source: RecorderCore.SourceFactory) throws -> TrackRecorder {
        let (levels, levelSink) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(8))
        let (health, healthSink) = AsyncStream.makeStream(of: TrackHealth.self, bufferingPolicy: .bufferingNewest(8))
        let core = try RecorderCore(url: url, t0: t0, tuning: tuning, fallback: fallback,
                                    levels: levelSink, health: healthSink, makeSource: source)
        return TrackRecorder(kind: kind, url: url, t0: t0, core: core, levels: levels, health: health)
    }

    /// Name of the input device the mic track is recording from right now;
    /// nil for the remote track or while no device is safe to open.
    public var inputDeviceName: String? { core.currentDeviceName }

    /// Sample rate and channel count of the file, fixed at open.
    public var fileFormat: (sampleRate: Double, channels: Int) { core.fileFormat }

    /// Pads the file with silence up to `hostTime`, closes it and returns its
    /// stats. Blocks until everything captured before `hostTime` is on disk;
    /// later calls return the same stats. Stop both tracks with the same
    /// `hostTime` and they end on the same frame.
    public func stop(at hostTime: UInt64) -> TrackStats {
        core.stop(at: hostTime)
    }

    /// Rebuilds after the usual 0.5 s debounce, exactly as a device listener
    /// reporting `reason` would.
    func requestRebuild(_ reason: RebuildReason) { core.requestRebuild(reason) }

    #if DEBUG
    /// Pretend no buffers arrive, to exercise the stall rebuild. Ends at the
    /// next rebuild, as a real stall would.
    public func simulateStall() { core.simulate(.stall) }
    /// Pretend every buffer is exact zero, to exercise the zero-buffer rule
    /// and, because it survives rebuilds, the permission suspicion.
    public func simulateZeros() { core.simulate(.zeros) }
    #endif
}

// MARK: - Core

/// Everything mutable, confined to `queue`. Kept apart from the public facade
/// so the timer can own it strongly while the facade's deinit stays cheap.
final class RecorderCore: @unchecked Sendable {
    enum Simulation { case stall, zeros }

    private let queue: DispatchQueue
    private let file: TrackFile
    private let source: any CaptureSource
    private var stream: CaptureStream?
    private var monitor: CaptureHealthMonitor
    private var rate = RateEstimator()
    private let levelSink: AsyncStream<Double>.Continuation
    private let healthSink: AsyncStream<TrackHealth>.Continuation
    private var timer: DispatchSourceTimer?
    private var pendingRebuild: DispatchWorkItem?
    /// Consumer-side copy of one chunk; far larger than any IO cycle.
    private let scratch: UnsafeMutablePointer<Float>
    private static let scratchFrames = 65_536

    private var stats = TrackStats()
    private var finalStats: TrackStats?
    private var overallPeak: Float = 0
    private var tickPeak: Float = 0
    private var tickFrames = 0
    private var tickNonZero = false
    private var lastHealthTick: UInt64
    private var lastRebuild: UInt64
    /// The last `open()` threw (as opposed to finding nothing safe to open).
    private var openFailed = false
    private var simulatingStall = false
    private var simulatingZeros = false
    private let deviceNames = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let current = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Chunks younger than this stay in the ring, so nothing past a stop time
    /// given slightly in the past is ever written (both tracks end together).
    static let holdback = 0.5
    static let drainInterval = 0.1
    static let rebuildDebounce = 0.5
    static let heartbeatDelay = 1.2
    static let maxRetries = 6
    /// The mic's "better device" poll waits this long after any rebuild.
    static let deviceSwitchCooldown = 5.0

    /// Builds the source from (the recorder's queue, which its listeners must
    /// deliver on; a rebuild request; a callback naming each device opened).
    typealias SourceFactory = (DispatchQueue, @escaping @Sendable (RebuildReason) -> Void,
                               @escaping @Sendable (String) -> Void) -> any CaptureSource

    init(url: URL, t0: UInt64, tuning: CaptureHealthMonitor.Tuning, fallback: (rate: Double, channels: Int),
         levels: AsyncStream<Double>.Continuation, health: AsyncStream<TrackHealth>.Continuation,
         makeSource: SourceFactory) throws {
        let queue = DispatchQueue(label: "\(CallTapIdentity.bundleIDPrefix).capture.\(url.lastPathComponent)",
                                  qos: .userInitiated)
        self.queue = queue
        levelSink = levels
        healthSink = health
        monitor = CaptureHealthMonitor(tuning: tuning)
        lastHealthTick = HostTime.now
        lastRebuild = HostTime.now

        let box = WeakBox<RecorderCore>()
        let names = deviceNames
        source = makeSource(queue, { reason in box.value?.scheduleRebuild(reason) }) { name in
            names.withLock { if !$0.contains(name) { $0.append(name) } }
        }

        // Open on the queue: listeners deliver there and must not race the open.
        let source = source
        do {
            let stream = try queue.sync { try source.open() }
            file = try TrackFile(url: url, sampleRate: stream?.sampleRate ?? fallback.rate,
                                 channels: stream?.channels ?? fallback.channels, t0: t0)
            self.stream = stream
        } catch {
            queue.sync { source.stopWatching(); source.close() }
            throw error
        }
        scratch = .allocate(capacity: Self.scratchFrames * CaptureStream.maxChannels)
        queue.sync {
            box.value = self
            current.withLock { $0 = source.deviceName }
            healthSink.yield(.ok)
            startTimer()
            scheduleHeartbeat(reason: nil, attempt: 0)
        }
        Log.capture.info("recording \(url.lastPathComponent, privacy: .public) at \(self.file.format.sampleRate) Hz, \(self.file.format.channelCount) ch")
    }

    deinit { scratch.deallocate() }

    var currentDeviceName: String? { current.withLock { $0 } }
    var fileFormat: (sampleRate: Double, channels: Int) { (file.format.sampleRate, Int(file.format.channelCount)) }

    // MARK: Stop

    func stop(at hostTime: UInt64) -> TrackStats {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync {
            if let finalStats { return finalStats }
            shutdownSource()
            file.end(at: hostTime)
            drain(cutoff: nil)
            file.finish()
            var result = stats
            result.duration = file.aligned.duration
            result.filledSilenceSeconds = file.aligned.filledSilenceSeconds
            result.peakDB = Level.dBFS(peak: overallPeak)
            result.inputDevices = deviceNames.withLock { $0 }
            finalStats = result
            levelSink.finish()
            healthSink.finish()
            return result
        }
    }

    /// The facade went away without `stop`: release the devices, keep what was written.
    func abandon() {
        queue.async { [self] in
            guard finalStats == nil else { return }
            shutdownSource()
            drain(cutoff: nil)
            file.finish()
            finalStats = stats
            levelSink.finish()
            healthSink.finish()
        }
    }

    private func shutdownSource() {
        timer?.cancel()
        timer = nil
        pendingRebuild?.cancel()
        pendingRebuild = nil
        source.stopWatching()
        source.close()
    }

    // MARK: Draining

    private func startTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval, leeway: .milliseconds(20))
        timer.setEventHandler { [self] in tick() }
        timer.resume()
        self.timer = timer
    }

    private func tick() {
        let now = HostTime.now
        drain(cutoff: now - min(now, HostTime.ticks(forSeconds: Self.holdback)))
        let elapsed = HostTime.seconds(from: lastHealthTick, to: now)
        if elapsed >= 1 {
            lastHealthTick = now
            healthTick(seconds: elapsed, now: now)
        }
    }

    /// Moves chunks that started before `cutoff` (all when nil) into the file.
    private func drain(cutoff: UInt64?) {
        guard let stream else { return }
        while let next = stream.ring.peek() {
            if let cutoff, next.hostTime > cutoff { break }
            guard let chunk = stream.ring.read(into: scratch, capacity: Self.scratchFrames) else { break }
            consume(chunk, from: stream)
        }
    }

    private func consume(_ chunk: RingBuffer.Chunk, from stream: CaptureStream) {
        if simulatingStall { return }
        let count = chunk.frames * stream.channels
        if simulatingZeros { scratch.update(repeating: 0, count: count) }
        let peak = Level.peak(of: scratch, count: count)
        tickPeak = max(tickPeak, peak)
        overallPeak = max(overallPeak, peak)
        tickFrames += chunk.frames
        tickNonZero = tickNonZero || peak > 0
        rate.add(frames: chunk.frames, hostTime: chunk.hostTime)
        file.append(scratch, frames: chunk.frames, hostTime: chunk.hostTime,
                    sourceRate: stream.sampleRate, sourceChannels: stream.channels)
    }

    // MARK: Health

    private func healthTick(seconds: Double, now: UInt64) {
        var measured: Double?
        if rate.span >= monitor.tuning.rateWindowSeconds {
            measured = rate.measuredRate
            rate.reset()
        }
        let tick = CaptureHealthMonitor.Tick(
            seconds: seconds, targetActive: source.isTargetActive(), frames: tickFrames, nonZero: tickNonZero,
            measuredRate: measured, declaredRate: stream?.sampleRate ?? 0)
        levelSink.yield(tickFrames > 0 ? Level.dBFS(peak: tickPeak) : Level.silence)
        tickPeak = 0
        tickFrames = 0
        tickNonZero = false

        for verdict in monitor.observe(tick) {
            switch verdict {
            case .rebuild(let reason):
                if reason == .frameRateMismatch, let measured {
                    Log.capture.notice("delivered \(measured) frames/s, declared \(self.stream?.sampleRate ?? 0)")
                }
                rebuild(reason)
            case .suspectNoPermission:
                Log.capture.error("exact zeros for a minute while the target plays; System Audio Recording may be off")
                healthSink.yield(.suspectNoPermission)
            case .recovered:
                healthSink.yield(.ok)
            }
        }
        if pendingRebuild == nil, HostTime.seconds(from: lastRebuild, to: now) >= Self.deviceSwitchCooldown,
           let reason = source.pendingChange() {
            rebuild(reason)
        }
    }

    // MARK: Rebuilding

    private func scheduleRebuild(_ reason: RebuildReason) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard finalStats == nil, timer != nil else { return }
        pendingRebuild?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingRebuild = nil
            self?.rebuild(reason)
        }
        pendingRebuild = work
        queue.asyncAfter(deadline: .now() + Self.rebuildDebounce, execute: work)
    }

    /// Full rebuild: close the source (IO proc, aggregate, tap), write out what
    /// it delivered, reopen with freshly resolved targets. `attempt` > 0 is a
    /// heartbeat retry of the same rebuild, not counted again.
    private func rebuild(_ reason: RebuildReason, attempt: Int = 0) {
        guard finalStats == nil, timer != nil else { return }
        pendingRebuild?.cancel()
        pendingRebuild = nil
        source.close()
        drain(cutoff: nil)
        stream = nil
        rate.reset()
        lastRebuild = HostTime.now
        if attempt == 0 {
            simulatingStall = false
            stats.rebuilds += 1
            stats.rebuildReasons.append(reason)
            monitor.noteRebuild()
            healthSink.yield(.rebuilt(reason: reason))
        }
        do {
            stream = try source.open()
            openFailed = false
        } catch {
            openFailed = true
            Log.capture.error("rebuild (\(reason.rawValue, privacy: .public)) attempt \(attempt + 1) failed: \(String(describing: error), privacy: .public)")
        }
        current.withLock { $0 = source.deviceName }
        Log.capture.info("rebuilt (\(reason.rawValue, privacy: .public)), attempt \(attempt + 1)")
        scheduleHeartbeat(reason: reason, attempt: attempt)
    }

    /// 1.2 s after (re)opening, the stream must have delivered something; if
    /// not, or if opening threw, try again, up to `maxRetries` times. A source
    /// with nothing safe to open (no stream, no error) waits for `pendingChange`.
    private func scheduleHeartbeat(reason: RebuildReason?, attempt: Int) {
        let opened = stream
        guard opened != nil || openFailed else { return }
        let before = opened?.ring.publishedChunks ?? 0
        queue.asyncAfter(deadline: .now() + Self.heartbeatDelay) { [weak self] in
            guard let self, self.finalStats == nil, self.timer != nil, self.stream === opened else { return }
            let delivered = (opened?.ring.publishedChunks ?? 0) > before
            guard !delivered, attempt < Self.maxRetries else { return }
            Log.capture.notice("no audio \(Self.heartbeatDelay) s after (re)open; retry \(attempt + 1)")
            self.rebuild(reason ?? .noBuffers, attempt: attempt + 1)
        }
    }

    func requestRebuild(_ reason: RebuildReason) {
        queue.async { [self] in scheduleRebuild(reason) }
    }

    // MARK: Debug

    func simulate(_ simulation: Simulation) {
        queue.async { [self] in
            switch simulation {
            case .stall: simulatingStall = true
            case .zeros: simulatingZeros = true
            }
        }
    }
}

/// Lets the source's change callback reach the core without a retain cycle
/// and before the core has finished initialising.
private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
}

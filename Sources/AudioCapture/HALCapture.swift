import CallTapCore
import CoreAudio
import Foundation

/// What one open IO session produces: the ring it fills and the format of the
/// frames in it (interleaved Float32).
final class CaptureStream: Sendable {
    let ring: RingBuffer
    let sampleRate: Double
    let channels: Int

    /// The ring holds this much audio, enough to ride out a slow disk or a
    /// long rebuild on the writer queue.
    static let ringSeconds = 8.0
    /// Files and rings never carry more than this many channels: the tap is a
    /// stereo mixdown, and a 32-channel interface would otherwise write 6 MB/s.
    static let maxChannels = 2

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = min(max(channels, 1), Self.maxChannels)
        ring = RingBuffer(capacityFrames: Int(sampleRate * Self.ringSeconds), channels: self.channels)
    }
}

/// A started IO proc on one device that copies its input into a `CaptureStream`.
/// The block runs on the HAL's real-time thread and only calls `RingBuffer.write`.
final class HALInputIO {
    let device: AudioObjectID
    private var procID: AudioDeviceIOProcID?
    private var running = false

    /// - Parameter firstBuffer: index of the first input buffer that belongs
    ///   to the stream (an aggregate lists sub-device inputs before taps).
    init(device: AudioObjectID, firstBuffer: Int, bytesPerFrame: Int, stream: CaptureStream) throws {
        self.device = device
        let ring = stream.ring
        var procID: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { _, input, inputTime, _, _ in
            let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard firstBuffer < list.count else { return }
            let frames = Int(list[firstBuffer].mDataByteSize) / bytesPerFrame
            let stamp = inputTime.pointee
            let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
            ring.write(bufferList: input, firstBuffer: firstBuffer, frames: frames, hostTime: host)
        }, "AudioDeviceCreateIOProcIDWithBlock")
        self.procID = procID
        Self.disableOutputStreams(device: device, procID: procID)
    }

    func start() throws {
        guard let procID, !running else { return }
        try check(AudioDeviceStart(device, procID), "AudioDeviceStart")
        running = true
    }

    /// Stops and destroys the IO proc. Idempotent; returns after the last
    /// callback has finished, so the ring has no producer afterwards.
    func invalidate() {
        guard let procID else { return }
        if running { AudioDeviceStop(device, procID) }
        AudioDeviceDestroyIOProcID(device, procID)
        self.procID = nil
        running = false
    }

    deinit { invalidate() }

    /// We never play anything: telling the HAL our proc uses no output stream
    /// means it gets NULL output buffers and can never leak noise to a device.
    private static func disableOutputStreams(device: AudioObjectID, procID: AudioDeviceIOProcID?) {
        guard let procID else { return }
        let streams = AudioObject.objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        guard !streams.isEmpty else { return }
        let size = MemoryLayout<AudioHardwareIOProcStreamUsage>.size
            + MemoryLayout<UInt32>.stride * max(0, streams.count - 1)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size,
                                                   alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(streams.count)
        var address = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeOutput)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(size), raw)
        if status != noErr {
            Log.capture.debug("IOProc output stream usage not set: \(status)")
        }
    }
}

// MARK: - Process tap

/// One process tap inside a private aggregate device, started. Rebuilding a
/// remote track means invalidating this and making a new one (§5.2).
final class ProcessTapSession {
    let stream: CaptureStream
    /// The device that clocks the aggregate; its rate/format changes trigger rebuilds.
    let clockDevice: AudioObjectID
    private(set) var tapID: AudioObjectID
    let usesProcessRestore: Bool
    private var aggregateID: AudioObjectID
    private var io: HALInputIO?

    /// - Parameters:
    ///   - processes: audio process objects to tap.
    ///   - bundleIDs: non-empty only for single-app targets; on macOS 26+ the
    ///     tap then follows the app across restarts. Never for browsers.
    ///   - muteBehavior: `.unmuted` for calls; the permission self-test mutes.
    init(processes: [AudioObjectID], bundleIDs: [String], muteBehavior: CATapMuteBehavior) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "\(CallTapIdentity.name) tap"
        description.isPrivate = true
        description.muteBehavior = muteBehavior
        description.isExclusive = false
        description.isMixdown = true
        description.isMono = false
        var restore = false
        if #available(macOS 26.0, *) {
            // Set both explicitly: macOS 27 defaults restore to true.
            restore = !bundleIDs.isEmpty
            if restore { description.bundleIDs = bundleIDs }
            description.isProcessRestoreEnabled = restore
        }
        usesProcessRestore = restore

        var tap = AudioObject.unknown
        try check(AudioHardwareCreateProcessTap(description, &tap), "AudioHardwareCreateProcessTap")
        var aggregate = AudioObject.unknown
        do {
            guard let clock = Self.clockDevice(),
                  let clockUID = AudioObject.string(clock, kAudioDevicePropertyDeviceUID) else {
                throw CoreAudioError("finding an output device to clock the tap", kAudioHardwareBadDeviceError)
            }
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "\(CallTapIdentity.name) capture",
                kAudioAggregateDeviceUIDKey: "\(CallTapIdentity.bundleIDPrefix).aggregate.\(UUID().uuidString)",
                kAudioAggregateDeviceMainSubDeviceKey: clockUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                // IO runs continuously, so "no buffers" always means a dead
                // device and the stall rule can trust it (PHASE1 R2.4 b).
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clockUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ]],
            ]
            try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
                      "AudioHardwareCreateAggregateDevice")
            let layout = try Self.tapStreamLayout(aggregate: aggregate, tap: tap)
            let stream = CaptureStream(sampleRate: layout.sampleRate, channels: layout.channels)
            io = try HALInputIO(device: aggregate, firstBuffer: layout.firstBuffer,
                                bytesPerFrame: layout.bytesPerFrame, stream: stream)
            self.stream = stream
            clockDevice = clock
        } catch {
            if aggregate != AudioObject.unknown { AudioHardwareDestroyAggregateDevice(aggregate) }
            AudioHardwareDestroyProcessTap(tap)
            throw error
        }
        tapID = tap
        aggregateID = aggregate
    }

    func start() throws { try io?.start() }

    /// Stop, destroy IO proc, destroy aggregate, destroy tap. Idempotent.
    func invalidate() {
        io?.invalidate()
        io = nil
        if aggregateID != AudioObject.unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObject.unknown
        }
        if tapID != AudioObject.unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObject.unknown
        }
    }

    deinit { invalidate() }

    /// The built-in output when there is one, else the default output. A
    /// Bluetooth headset that drops to 16 kHz for its mic must not become the
    /// aggregate's clock, or the file is labelled 48 kHz and plays fast.
    static func clockDevice() -> AudioObjectID? {
        let devices = AudioObject.objects(AudioObject.system, kAudioHardwarePropertyDevices)
        let builtIn = devices.first { device in
            AudioObject.uint32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
                && !AudioObject.bufferChannels(device, scope: kAudioObjectPropertyScopeOutput).isEmpty
        }
        return builtIn ?? AudioObject.defaultOutputDevice()
    }

    private struct TapLayout {
        var sampleRate: Double
        var channels: Int
        var firstBuffer: Int
        var bytesPerFrame: Int
    }

    /// Where the tap's frames sit in the aggregate's input buffers, at the
    /// aggregate's real rate (taps are listed after sub-device inputs).
    private static func tapStreamLayout(aggregate: AudioObjectID, tap: AudioObjectID) throws -> TapLayout {
        guard let tapFormat = AudioObject.get(tap, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription()),
              tapFormat.mFormatID == kAudioFormatLinearPCM,
              tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              tapFormat.mBitsPerChannel == 32, tapFormat.mChannelsPerFrame > 0 else {
            throw CoreAudioError("reading a Float32 tap format", kAudioHardwareUnsupportedOperationError)
        }
        let channels = Int(tapFormat.mChannelsPerFrame)
        let nonInterleaved = tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let buffers = AudioObject.bufferChannels(aggregate, scope: kAudioObjectPropertyScopeInput)
        let tapBuffers = nonInterleaved ? channels : 1
        guard buffers.count >= tapBuffers else {
            throw CoreAudioError("finding the tap's input stream", kAudioHardwareBadStreamError)
        }
        let inputStreams = AudioObject.objects(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let streamRate = inputStreams.last.flatMap(AudioObject.streamFormat)?.mSampleRate ?? 0
        let nominal = AudioObject.double(aggregate, kAudioDevicePropertyNominalSampleRate) ?? 0
        let rate = [streamRate, nominal, tapFormat.mSampleRate].first { $0 > 0 } ?? 48_000
        let firstBuffer = buffers.count - tapBuffers
        return TapLayout(sampleRate: rate, channels: channels, firstBuffer: firstBuffer,
                         bytesPerFrame: buffers[firstBuffer] * MemoryLayout<Float>.size)
    }
}

// MARK: - Input device

/// A started IO proc on one physical input device. Never changes the
/// device's rate, format or volume, and opens voice processing only when
/// another process already has (see `VoiceProcessingInputIO`).
final class InputDeviceSession {
    let stream: CaptureStream
    let device: AudioObjectID
    let name: String
    /// Recording through our own voice-processing unit, because the call app runs one.
    let voiceProcessed: Bool
    private var io: HALInputIO?
    private var vpio: VoiceProcessingInputIO?

    init(device: AudioObjectID) throws {
        self.device = device
        name = AudioObject.string(device, kAudioObjectPropertyName) ?? "Unknown input"
        if VoiceProcessingInputIO.isVoiceProcessed(device) {
            let vpio = try VoiceProcessingInputIO(device: device)
            self.vpio = vpio
            stream = vpio.stream
            voiceProcessed = true
            Log.capture.info("\(self.name, privacy: .public) is voice-processed by another app; recording through voice processing")
            return
        }
        voiceProcessed = false
        let streams = AudioObject.objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let buffers = AudioObject.bufferChannels(device, scope: kAudioObjectPropertyScopeInput)
        guard let first = streams.first.flatMap(AudioObject.streamFormat), let firstBuffer = buffers.first,
              firstBuffer > 0 else {
            throw CoreAudioError("reading the input format of \(name)", kAudioHardwareBadStreamError)
        }
        // The HAL hands an IO proc each stream's virtual format, which is
        // Float32 on every current driver; anything else is not recorded
        // rather than reconfigured.
        guard first.mFormatID == kAudioFormatLinearPCM, first.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              first.mBitsPerChannel == 32 else {
            throw CoreAudioError("\(name) does not deliver Float32", kAudioHardwareUnsupportedOperationError)
        }
        let nominal = AudioObject.double(device, kAudioDevicePropertyNominalSampleRate) ?? 0
        let rate = first.mSampleRate > 0 ? first.mSampleRate : nominal
        guard rate > 0 else {
            throw CoreAudioError("reading the sample rate of \(name)", kAudioHardwareBadDeviceError)
        }
        stream = CaptureStream(sampleRate: rate, channels: buffers.reduce(0, +))
        io = try HALInputIO(device: device, firstBuffer: 0,
                            bytesPerFrame: firstBuffer * MemoryLayout<Float>.size, stream: stream)
    }

    func start() throws {
        try io?.start()
        try vpio?.start()
    }

    func invalidate() {
        io?.invalidate()
        io = nil
        vpio?.invalidate()
        vpio = nil
    }

    deinit { invalidate() }
}

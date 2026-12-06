import AudioToolbox
import CallTapCore
import CoreAudio
import Foundation

/// The microphone through a VoiceProcessingIO unit, used only while another
/// process (the call app: avconferenced, a browser, Zoom) already runs voice
/// processing on the built-in mic.
///
/// While any VoiceProcessingIO unit is open, the audio server adds extra
/// channels to the built-in mic's input stream and a plain IO proc reads only
/// the noise floor (measured: −64 dB on a real call against −20 dB without one).
/// Opening our own unit is what Firefox does for the same reason (Mozilla bug
/// 1910888); several such units run side by side and the call keeps its input.
/// Ours plays only silence and asks for the least ducking of other audio.
final class VoiceProcessingInputIO {
    let stream: CaptureStream
    private let unit: AudioUnit
    private let context: Context
    private var running = false

    /// State the real-time callback reads; never touched elsewhere while running.
    final class Context {
        let ring: RingBuffer
        let scratch: UnsafeMutablePointer<Float>
        let capacity: Int
        var unit: AudioUnit?

        init(ring: RingBuffer, capacity: Int) {
            self.ring = ring
            self.capacity = capacity
            scratch = .allocate(capacity: capacity)
            scratch.initialize(repeating: 0, count: capacity)
        }

        deinit { scratch.deallocate() }
    }

    /// Whether `device` is a built-in mic that some voice-processing unit has
    /// opened: its input stream then carries more channels than the mic alone.
    static func isVoiceProcessed(_ device: AudioObjectID) -> Bool {
        AudioObject.uint32(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
            && AudioObject.bufferChannels(device, scope: kAudioObjectPropertyScopeInput).reduce(0, +) > 1
    }

    init(device: AudioObjectID) throws {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_VoiceProcessingIO,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else {
            throw CoreAudioError("finding the voice-processing unit", kAudioUnitErr_InvalidElement)
        }
        var made: AudioUnit?
        try check(AudioComponentInstanceNew(component, &made), "AudioComponentInstanceNew(VoiceProcessingIO)")
        guard let unit = made else { throw CoreAudioError("creating the voice-processing unit", kAudio_ParamError) }
        self.unit = unit

        let rate = AudioObject.double(device, kAudioDevicePropertyNominalSampleRate).flatMap { $0 > 0 ? $0 : nil }
            ?? 48_000
        stream = CaptureStream(sampleRate: rate, channels: 1)
        context = Context(ring: stream.ring, capacity: 16_384)
        context.unit = unit

        do {
            var on: UInt32 = 1
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                           &on, UInt32(MemoryLayout<UInt32>.size)), "enabling voice-processing input")
            var id = device
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 1,
                                              &id, UInt32(MemoryLayout<AudioObjectID>.size))
            if status != noErr { Log.capture.notice("voice-processing unit keeps its own input device: \(status)") }

            var format = AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1,
                mBitsPerChannel: 32, mReserved: 0)
            let formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                           &format, formatSize), "setting the voice-processing input format")
            try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                           &format, formatSize), "setting the voice-processing output format")

            var ducking = AUVoiceIOOtherAudioDuckingConfiguration(mEnableAdvancedDucking: false, mDuckingLevel: .min)
            _ = AudioUnitSetProperty(unit, kAUVoiceIOProperty_OtherAudioDuckingConfiguration, kAudioUnitScope_Global,
                                     0, &ducking, UInt32(MemoryLayout<AUVoiceIOOtherAudioDuckingConfiguration>.size))

            let refCon = Unmanaged.passUnretained(context).toOpaque()
            var input = AURenderCallbackStruct(inputProc: Self.inputCallback, inputProcRefCon: refCon)
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                           &input, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
                      "setting the voice-processing input callback")
            var output = AURenderCallbackStruct(inputProc: Self.silenceCallback, inputProcRefCon: nil)
            try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                           &output, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
                      "setting the voice-processing output callback")
            try check(AudioUnitInitialize(unit), "AudioUnitInitialize(VoiceProcessingIO)")
        } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    func start() throws {
        guard !running else { return }
        try check(AudioOutputUnitStart(unit), "AudioOutputUnitStart(VoiceProcessingIO)")
        running = true
    }

    /// Stops and disposes of the unit. Idempotent; the ring has no producer afterwards.
    func invalidate() {
        guard context.unit != nil else { return }
        if running { AudioOutputUnitStop(unit) }
        running = false
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        context.unit = nil
    }

    deinit { invalidate() }

    /// Real-time thread: pull the processed mic into scratch, then into the ring.
    private static let inputCallback: AURenderCallback = { refCon, flags, timeStamp, _, frames, _ in
        let context = Unmanaged<Context>.fromOpaque(refCon).takeUnretainedValue()
        guard let unit = context.unit else { return noErr }
        let count = min(Int(frames), context.capacity)
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: 1, mDataByteSize: UInt32(count * MemoryLayout<Float>.size), mData: context.scratch))
        let status = AudioUnitRender(unit, flags, timeStamp, 1, UInt32(count), &list)
        guard status == noErr else { return status }
        let stamp = timeStamp.pointee
        let host = stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : mach_absolute_time()
        _ = context.ring.write(interleaved: context.scratch, frames: count, hostTime: host)
        return noErr
    }

    /// We never play anything: the output bus gets zeros.
    private static let silenceCallback: AURenderCallback = { _, flags, _, _, _, data in
        if let data {
            for buffer in UnsafeMutableAudioBufferListPointer(data) {
                if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
            }
        }
        flags.pointee.insert(.unitRenderAction_OutputIsSilence)
        return noErr
    }
}

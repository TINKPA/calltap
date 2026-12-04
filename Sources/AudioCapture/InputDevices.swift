import CoreAudio
import Foundation

/// An input device as the microphone track's "do no harm" rule sees it (§5.2).
public struct InputDeviceInfo: Sendable, Equatable {
    public enum Transport: Sendable, Equatable {
        case builtIn
        /// Bluetooth, Bluetooth LE or Continuity: opening its mic can switch
        /// the user's headset into hands-free mode or wake their phone.
        case wireless
        /// A virtual or aggregate device (loopback drivers, meeting apps' own
        /// devices): never picked unless the user made it the default.
        case virtual
        case wired
    }

    public let id: AudioObjectID
    public let name: String
    public let transport: Transport
    public let isDefault: Bool
    /// Another process is capturing from this device right now.
    public let inUseByOthers: Bool

    public init(id: AudioObjectID, name: String, transport: Transport, isDefault: Bool, inUseByOthers: Bool) {
        self.id = id
        self.name = name
        self.transport = transport
        self.isDefault = isDefault
        self.inUseByOthers = inUseByOthers
    }
}

/// Picks the microphone to record. Pure, so the rule is tested.
///
/// The default input wins unless it is a wireless device nobody else is
/// capturing from: opening that would force a Bluetooth headset from A2DP into
/// HFP and degrade the very call being recorded. Then the built-in mic, then
/// another wired device, then any wireless device already in use. nil means
/// there is nothing safe to open; the track records silence meanwhile.
public enum InputDeviceChooser {
    public static func choose(from devices: [InputDeviceInfo]) -> InputDeviceInfo? {
        let safe: (InputDeviceInfo) -> Bool = { $0.transport != .wireless || $0.inUseByOthers }
        if let preferred = devices.first(where: \.isDefault), safe(preferred) { return preferred }
        return devices.first { $0.transport == .builtIn }
            ?? devices.first { $0.transport == .wired }
            ?? devices.first { $0.transport == .wireless && $0.inUseByOthers }
    }

    /// The input devices on this Mac right now.
    static func currentDevices() -> [InputDeviceInfo] {
        let defaultInput = AudioObject.defaultInputDevice()
        let capturing = devicesCapturedByOtherProcesses()
        return AudioObject.objects(AudioObject.system, kAudioHardwarePropertyDevices).compactMap { device in
            let channels = AudioObject.bufferChannels(device, scope: kAudioObjectPropertyScopeInput).reduce(0, +)
            guard channels > 0 else { return nil }
            return InputDeviceInfo(
                id: device,
                name: AudioObject.string(device, kAudioObjectPropertyName) ?? "",
                transport: transport(AudioObject.uint32(device, kAudioDevicePropertyTransportType) ?? 0),
                isDefault: device == defaultInput,
                inUseByOthers: capturing.contains(device))
        }
    }

    static func transport(_ type: UInt32) -> InputDeviceInfo.Transport {
        switch type {
        case kAudioDeviceTransportTypeBuiltIn:
            .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
             kAudioDeviceTransportTypeContinuityCaptureWireless, kAudioDeviceTransportTypeContinuityCaptureWired:
            .wireless
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
             kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeUnknown:
            .virtual
        default:
            .wired
        }
    }

    /// Devices some other process is capturing from, by asking each audio
    /// process for its input devices (macOS 14.2+ process objects).
    private static func devicesCapturedByOtherProcesses() -> Set<AudioObjectID> {
        let me = getpid()
        var result = Set<AudioObjectID>()
        for process in AudioObject.objects(AudioObject.system, kAudioHardwarePropertyProcessObjectList) {
            guard AudioObject.uint32(process, kAudioProcessPropertyIsRunningInput) == 1,
                  let pid = AudioObject.get(process, kAudioProcessPropertyPID, initial: pid_t(0)), pid != me else {
                continue
            }
            result.formUnion(AudioObject.objects(process, kAudioProcessPropertyDevices,
                                                 scope: kAudioObjectPropertyScopeInput))
        }
        return result
    }
}

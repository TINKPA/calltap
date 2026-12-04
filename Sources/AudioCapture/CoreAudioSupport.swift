import CoreAudio
import Foundation

/// A Core Audio call that returned an error status.
public struct CoreAudioError: Error, CustomStringConvertible, Sendable {
    public let operation: String
    public let status: OSStatus

    public init(_ operation: String, _ status: OSStatus) {
        self.operation = operation
        self.status = status
    }

    public var description: String {
        let code = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        let fourCC = bytes.allSatisfy { (0x20...0x7e).contains($0) }
            ? " '" + String(decoding: bytes, as: UTF8.self) + "'" : ""
        return "\(operation) failed: OSStatus \(status)\(fourCC)"
    }
}

func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw CoreAudioError(operation, status) }
}

/// Typed access to `AudioObject` properties. Never used on the audio thread.
enum AudioObject {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func get<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       qualifier: (pointer: UnsafeRawPointer, size: UInt32)? = nil,
                       initial: T) -> T? {
        var address = address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, qualifier?.size ?? 0, qualifier?.pointer, &size, $0)
        }
        return status == noErr ? value : nil
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        get(object, selector, scope: scope, initial: UInt32(0))
    }

    static func double(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Double? {
        get(object, selector, initial: Float64(0))
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func streamFormat(_ stream: AudioObjectID) -> AudioStreamBasicDescription? {
        get(stream, kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
    }

    /// Channel count of each buffer the device delivers in `scope`.
    static func bufferChannels(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [Int] {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else {
            return []
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return [] }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.map { Int($0.mNumberChannels) }
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        get(system, kAudioHardwarePropertyDefaultOutputDevice, initial: unknown).flatMap { $0 == unknown ? nil : $0 }
    }

    static func defaultInputDevice() -> AudioObjectID? {
        get(system, kAudioHardwarePropertyDefaultInputDevice, initial: unknown).flatMap { $0 == unknown ? nil : $0 }
    }

    static func processObject(forPID pid: pid_t) -> AudioObjectID? {
        var pid = pid
        let object = withUnsafePointer(to: &pid) {
            get(system, kAudioHardwarePropertyTranslatePIDToProcessObject,
                qualifier: (UnsafeRawPointer($0), UInt32(MemoryLayout<pid_t>.size)), initial: unknown)
        }
        return object.flatMap { $0 == unknown ? nil : $0 }
    }

    static func isRunningOutput(process: AudioObjectID) -> Bool {
        (uint32(process, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
    }
}

/// A property listener that removes itself on `remove()` or deinit.
/// Blocks run on the given queue, never on the audio thread.
final class PropertyListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock
    private var installed = false

    init?(object: AudioObjectID, selector: AudioObjectPropertySelector,
          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          queue: DispatchQueue, handler: @escaping @Sendable () -> Void) {
        self.object = object
        self.address = AudioObject.address(selector, scope: scope)
        self.queue = queue
        self.block = { _, _ in handler() }
        installed = AudioObjectAddPropertyListenerBlock(object, &address, queue, block) == noErr
        if !installed { return nil }
    }

    func remove() {
        guard installed else { return }
        installed = false
        AudioObjectRemovePropertyListenerBlock(object, &address, queue, block)
    }

    deinit { remove() }
}

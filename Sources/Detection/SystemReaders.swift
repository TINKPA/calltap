import AppKit
import CallTapCore
import CoreAudio
import Darwin
import IOKit.pwr_mgt

/// An error from a Core Audio call, with the call that failed.
public struct CoreAudioError: Error, CustomStringConvertible, Sendable {
    public let operation: String
    public let status: OSStatus
    public var description: String { "\(operation) failed: OSStatus \(status)" }
}

/// Reads Core Audio process objects (macOS 14.2+ API; the app's floor is 14.4).
enum CoreAudioProcesses {
    /// What Core Audio itself knows about one process object.
    struct Raw {
        let objectID: AudioObjectID
        let pid: pid_t
        let bundleID: String
        let isRunningInput: Bool
        let isRunningOutput: Bool
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func objectIDs() throws -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        var status = AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
        guard status == noErr else { throw CoreAudioError(operation: "ProcessObjectList size", status: status) }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        status = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids)
        guard status == noErr else { throw CoreAudioError(operation: "ProcessObjectList", status: status) }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Nil when the object vanished between listing and reading.
    static func read(_ id: AudioObjectID) -> Raw? {
        guard let pid: pid_t = value(id, kAudioProcessPropertyPID) else { return nil }
        let input: UInt32 = value(id, kAudioProcessPropertyIsRunningInput) ?? 0
        let output: UInt32 = value(id, kAudioProcessPropertyIsRunningOutput) ?? 0
        return Raw(objectID: id, pid: pid, bundleID: string(id, kAudioProcessPropertyBundleID) ?? "",
                   isRunningInput: input != 0, isRunningOutput: output != 0)
    }

    private static func value<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.load(as: T.self)
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var result: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        guard status == noErr, let result else { return nil }
        return result.takeRetainedValue() as String
    }
}

/// BSD process facts that Core Audio does not carry.
enum ProcessTable {
    /// Parent PID from `sysctl(KERN_PROC_PID)`; nil when the process is gone.
    static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// The executable's name (`proc_name`), for helpers that have no `NSRunningApplication` name.
    static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 2 * Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The user-facing name: `NSRunningApplication.localizedName` ("Safari Graphics and Media"), else the process name.
    static func displayName(of pid: pid_t) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? name(of: pid)
    }

    /// Screen Sharing is in use: the Screen Sharing app is open (this Mac views
    /// another) or `screensharingd` runs (another Mac views this one; launchd
    /// starts it per connection and it exits when idle).
    static func screenSharingActive() -> Bool {
        let names: Set<String> = ["Screen Sharing", "screensharingd"]
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(Int(max(filled, 0))).contains { $0 > 0 && names.contains(name(of: $0)) }
    }
}

/// `IOPMCopyAssertionsByProcess`, no permission needed (§6.2 hint 1).
enum PowerAssertions {
    /// Assertions held by `pids`; other processes are left out to keep snapshots and traces small.
    static func read(for pids: Set<pid_t>) -> [pid_t: [PowerAssertion]] {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let dictionary = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [:] }
        var result: [pid_t: [PowerAssertion]] = [:]
        for (number, list) in dictionary {
            let pid = number.int32Value
            guard pids.contains(pid) else { continue }
            let assertions = list.compactMap { item -> PowerAssertion? in
                guard let id = (item["AssertionId"] as? NSNumber)?.uint32Value else { return nil }
                return PowerAssertion(id: id, type: item[kIOPMAssertionTypeKey] as? String ?? "",
                                      name: item[kIOPMAssertionNameKey] as? String ?? "")
            }
            if !assertions.isEmpty { result[pid] = assertions.sorted { $0.id < $1.id } }
        }
        return result
    }
}

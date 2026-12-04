@testable import AudioCapture
import CoreAudio
import Testing

@Suite struct InputDeviceChooserTests {
    typealias Device = InputDeviceInfo

    let builtIn = Device(id: 1, name: "MacBook Pro Microphone", transport: .builtIn, isDefault: false, inUseByOthers: false)
    let usb = Device(id: 3, name: "USB Mic", transport: .wired, isDefault: false, inUseByOthers: false)
    let loopback = Device(id: 4, name: "Loopback", transport: .virtual, isDefault: false, inUseByOthers: false)

    func airPods(isDefault: Bool = true, inUse: Bool) -> Device {
        Device(id: 2, name: "AirPods Pro", transport: .wireless, isDefault: isDefault, inUseByOthers: inUse)
    }

    @Test func idleBluetoothDefaultFallsBackToBuiltIn() {
        #expect(InputDeviceChooser.choose(from: [builtIn, airPods(inUse: false)]) == builtIn)
    }

    @Test func bluetoothAlreadyInUseIsRecorded() {
        let pods = airPods(inUse: true)
        #expect(InputDeviceChooser.choose(from: [builtIn, pods]) == pods)
    }

    @Test func wiredDefaultWins() {
        let usbDefault = Device(id: 3, name: "USB Mic", transport: .wired, isDefault: true, inUseByOthers: false)
        #expect(InputDeviceChooser.choose(from: [builtIn, usbDefault]) == usbDefault)
    }

    @Test func userChosenVirtualDefaultIsRespected() {
        let virtualDefault = Device(id: 4, name: "Loopback", transport: .virtual, isDefault: true, inUseByOthers: false)
        #expect(InputDeviceChooser.choose(from: [builtIn, virtualDefault]) == virtualDefault)
    }

    @Test func noBuiltInMicPrefersWiredOverVirtual() {
        // A Mac mini: no built-in mic.
        #expect(InputDeviceChooser.choose(from: [loopback, usb, airPods(inUse: false)]) == usb)
    }

    @Test func nothingSafeMeansNil() {
        #expect(InputDeviceChooser.choose(from: [loopback, airPods(inUse: false)]) == nil)
        #expect(InputDeviceChooser.choose(from: []) == nil)
    }

    @Test func nonDefaultBluetoothInUseIsALastResort() {
        let pods = airPods(isDefault: false, inUse: true)
        #expect(InputDeviceChooser.choose(from: [loopback, pods]) == pods)
    }

    @Test func transportMapping() {
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeBluetooth) == .wireless)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeBluetoothLE) == .wireless)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeContinuityCaptureWireless) == .wireless)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeUSB) == .wired)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeVirtual) == .virtual)
        #expect(InputDeviceChooser.transport(kAudioDeviceTransportTypeAggregate) == .virtual)
    }
}

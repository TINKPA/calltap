import CallTapCore
import CoreAudio
import Foundation

/// The device side of a track: opens IO into a `CaptureStream`, closes it, and
/// reports changes that call for a rebuild. All methods run on the recorder's
/// queue; `onChange` is called there too.
protocol CaptureSource: AnyObject, Sendable {
    /// Opens and starts IO. nil means there is nothing safe to open right now
    /// (the track records silence until a later rebuild succeeds).
    func open() throws -> CaptureStream?
    /// Stops IO and releases every Core Audio object. Idempotent.
    func close()
    /// Whether the thing being recorded is producing audio right now, so that
    /// missing or zero buffers are a fault rather than silence.
    func isTargetActive() -> Bool
    /// Polled once per second; a reason means "rebuild now".
    func pendingChange() -> RebuildReason?
    /// Name of the device the last `open()` used.
    var deviceName: String? { get }
    func stopWatching()
}

// MARK: - Remote

/// The calling app's output, through a process tap (§5.2).
///
/// Confined to the recorder's queue, which is why it is `@unchecked Sendable`.
final class ProcessTapSource: CaptureSource, @unchecked Sendable {
    private let targets: TapTargets
    private var objects: [AudioObjectID]
    private let queue: DispatchQueue
    private let onChange: @Sendable (RebuildReason) -> Void
    private var session: ProcessTapSession?
    private var sessionListeners: [PropertyListener] = []
    private var systemListeners: [PropertyListener] = []

    init(targets: TapTargets, queue: DispatchQueue, onChange: @escaping @Sendable (RebuildReason) -> Void) {
        self.targets = targets
        objects = targets.objectIDs
        self.queue = queue
        self.onChange = onChange
        let system = AudioObject.system
        systemListeners = [
            PropertyListener(object: system, selector: kAudioHardwarePropertyDefaultOutputDevice, queue: queue) {
                onChange(.defaultOutputChanged)
            },
            PropertyListener(object: system, selector: kAudioHardwarePropertyProcessObjectList, queue: queue) {
                [weak self] in self?.processListChanged()
            },
        ].compactMap { $0 }
    }

    var deviceName: String? { nil }

    func open() throws -> CaptureStream? {
        close()
        let fresh = targets.resolve()
        if !fresh.isEmpty { objects = fresh }
        let session = try ProcessTapSession(processes: objects, bundleIDs: targets.bundleIDs, muteBehavior: .unmuted)
        try session.start()
        self.session = session
        let onChange = onChange
        sessionListeners = [
            PropertyListener(object: session.clockDevice, selector: kAudioDevicePropertyNominalSampleRate,
                             queue: queue) { onChange(.sampleRateChanged) },
            PropertyListener(object: session.clockDevice, selector: kAudioDevicePropertyStreamConfiguration,
                             scope: kAudioObjectPropertyScopeOutput, queue: queue) { onChange(.streamFormatChanged) },
            PropertyListener(object: session.tapID, selector: kAudioTapPropertyFormat,
                             queue: queue) { onChange(.streamFormatChanged) },
        ].compactMap { $0 }
        return session.stream
    }

    func close() {
        sessionListeners.forEach { $0.remove() }
        sessionListeners = []
        session?.invalidate()
        session = nil
    }

    func isTargetActive() -> Bool {
        if objects.contains(where: AudioObject.isRunningOutput) { return true }
        // A restore-enabled tap follows a restarted app that `objects` misses.
        return session?.usesProcessRestore == true && targets.resolve().contains(where: AudioObject.isRunningOutput)
    }

    func pendingChange() -> RebuildReason? { nil }

    func stopWatching() {
        systemListeners.forEach { $0.remove() }
        systemListeners = []
    }

    /// An app restarted its audio helper: re-resolve, rebuild if the set of
    /// objects changed. On macOS 26+ a single-app tap follows the app by
    /// bundle ID itself, so no rebuild is needed there.
    private func processListChanged() {
        guard session?.usesProcessRestore != true else { return }
        let fresh = targets.resolve()
        if !fresh.isEmpty, Set(fresh) != Set(objects) {
            onChange(.targetRestarted)
        }
    }
}

// MARK: - Microphone

/// Your side, through the HAL on the input device `InputDeviceChooser` picks.
///
/// Confined to the recorder's queue, which is why it is `@unchecked Sendable`.
final class InputDeviceSource: CaptureSource, @unchecked Sendable {
    private let queue: DispatchQueue
    private let onChange: @Sendable (RebuildReason) -> Void
    private let deviceUsed: @Sendable (String) -> Void
    private var session: InputDeviceSession?
    private var sessionListeners: [PropertyListener] = []
    private var systemListeners: [PropertyListener] = []
    private(set) var deviceName: String?

    /// - Parameter deviceUsed: told the name of every device opened.
    init(queue: DispatchQueue, onChange: @escaping @Sendable (RebuildReason) -> Void,
         deviceUsed: @escaping @Sendable (String) -> Void) {
        self.queue = queue
        self.onChange = onChange
        self.deviceUsed = deviceUsed
        let system = AudioObject.system
        systemListeners = [
            PropertyListener(object: system, selector: kAudioHardwarePropertyDefaultInputDevice, queue: queue) {
                onChange(.inputDeviceChanged)
            },
        ].compactMap { $0 }
    }

    func open() throws -> CaptureStream? {
        close()
        guard let choice = InputDeviceChooser.choose(from: InputDeviceChooser.currentDevices()) else {
            Log.capture.notice("no microphone is safe to open; mic track records silence for now")
            deviceName = nil
            return nil
        }
        let session = try InputDeviceSession(device: choice.id)
        try session.start()
        self.session = session
        deviceName = session.name
        deviceUsed(session.name)
        let onChange = onChange
        let device = session.device
        // Through voice processing the unit converts to our fixed format, and
        // its own channel changes must not trigger a rebuild loop.
        let formatListeners = session.voiceProcessed ? [] : [
            PropertyListener(object: device, selector: kAudioDevicePropertyNominalSampleRate,
                             queue: queue) { onChange(.sampleRateChanged) },
            PropertyListener(object: device, selector: kAudioDevicePropertyStreamConfiguration,
                             scope: kAudioObjectPropertyScopeInput, queue: queue) { onChange(.streamFormatChanged) },
        ]
        sessionListeners = (formatListeners + [
            PropertyListener(object: device, selector: kAudioDevicePropertyDeviceIsAlive,
                             queue: queue) { onChange(.inputDeviceChanged) },
        ]).compactMap { $0 }
        return session.stream
    }

    func close() {
        sessionListeners.forEach { $0.remove() }
        sessionListeners = []
        session?.invalidate()
        session = nil
    }

    func isTargetActive() -> Bool { session != nil }

    /// A better device became safe (the call app opened the headset mic) or
    /// the current one became unsafe; switch to what the chooser picks now.
    func pendingChange() -> RebuildReason? {
        let choice = InputDeviceChooser.choose(from: InputDeviceChooser.currentDevices())
        return choice?.id == session?.device ? nil : .inputDeviceChanged
    }

    func stopWatching() {
        systemListeners.forEach { $0.remove() }
        systemListeners = []
    }
}

import AppKit
import CallTapCore
import CoreAudio
import Foundation
import os

/// Live side of detection: Core Audio process-list listeners plus a 1 s
/// safety poll, Screen Sharing state, power assertions and browser hints,
/// emitted as one `AudioSnapshot` per evaluation (§5.3, §6).
///
/// Events (a process starts or stops using the mic or output, the process
/// list changes) produce a snapshot within ~50 ms; the poll guarantees one
/// at least every second. Apple Events and Accessibility reads can take a
/// while, so they run on their own queue and feed a short-lived cache that
/// snapshots read from; they are only attempted for browsers whose own
/// processes are using the mic.
public final class AudioProcessMonitor: @unchecked Sendable {
    // Thread safety: `shared` is guarded by its lock; the listener and timer
    // properties below it are touched only on `queue`.
    public let snapshots: AsyncStream<AudioSnapshot>
    private let continuation: AsyncStream<AudioSnapshot>.Continuation
    private let clock: any Clock
    private let queue = DispatchQueue(label: CallTapIdentity.bundleIDPrefix + ".process-monitor", qos: .userInitiated)
    private let hintQueue = DispatchQueue(label: CallTapIdentity.bundleIDPrefix + ".browser-hints", qos: .utility)
    private let shared: OSAllocatedUnfairLock<Shared>

    private var running = false
    private var listListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var timer: (any DispatchSourceTimer)?
    private var emitPending = false

    /// A browser hint is reused for this long before it is read again.
    static let hintLifetime: TimeInterval = 5

    private struct Shared {
        var catalog: AppCatalog
        var hintSources = BrowserHintSources()
        var onAutomationConsentNeeded: (@Sendable (String) -> Void)?
        /// Parent PID and display name per PID; both are fixed for a process's lifetime.
        var identities: [pid_t: (parentPID: pid_t, name: String)] = [:]
        var hintCache: [String: (time: TimeInterval, hint: MeetingHint?)] = [:]
        var hintsInFlight: Set<String> = []
        var consentRequested: Set<String> = []
    }

    public init(clock: any Clock = SystemClock()) {
        self.clock = clock
        let catalog = (try? AppCatalog.bundled()) ?? AppCatalog(schema: 1, apps: [], infra: [])
        shared = OSAllocatedUnfairLock(initialState: Shared(catalog: catalog))
        (snapshots, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    deinit {
        tearDown()
        continuation.finish()
    }

    // MARK: - Configuration

    /// The catalog used to find browsers for hints; set it when the user edits the app list.
    public var catalog: AppCatalog {
        get { shared.withLock { $0.catalog } }
        set { shared.withLock { $0.catalog = newValue } }
    }

    /// Which permission-gated browser hint sources to use (Settings › Browsers).
    /// Power assertions are always read. Turning a source off drops its cached hints.
    public var hintSources: BrowserHintSources {
        get { shared.withLock { $0.hintSources } }
        set { shared.withLock { $0.hintSources = newValue; $0.hintCache = [:] } }
    }

    /// Called (on a background queue) once per browser per launch when Apple
    /// Events hints are on, that browser is using the mic, and the user has
    /// not yet answered the Automation prompt for it. The UI decides whether
    /// to call `requestAutomationPermission(for:)`; the monitor never prompts.
    public var onAutomationConsentNeeded: (@Sendable (String) -> Void)? {
        get { shared.withLock { $0.onAutomationConsentNeeded } }
        set { shared.withLock { $0.onAutomationConsentNeeded = newValue } }
    }

    // MARK: - Lifecycle

    /// Begin emitting snapshots. Calling it again while running does nothing.
    public func start() throws {
        try queue.sync { try startOnQueue() }
    }

    /// Pause: remove the listeners and the poll. `start()` resumes on the same stream,
    /// which finishes only when the monitor is released.
    public func stop() {
        queue.sync { tearDown() }
    }

    /// One snapshot right now, for `calltap list`. Browser hints are read
    /// synchronously when enabled and permitted (no prompt is ever shown).
    public func snapshotNow() throws -> AudioSnapshot {
        try makeSnapshot(readHintsNow: true)
    }

    /// The current audio processes without hints or caching: the input for
    /// `AppCatalog.objectIDs(for:in:)` when a recording re-resolves its targets.
    public static func currentProcesses() throws -> [AudioProcessInfo] {
        try CoreAudioProcesses.objectIDs().compactMap(CoreAudioProcesses.read).map { raw in
            makeInfo(raw, parentPID: ProcessTable.parentPID(of: raw.pid) ?? 0, name: ProcessTable.displayName(of: raw.pid))
        }
    }

    // MARK: - Automation permission (§6.2 hint 2)

    /// Where the Automation permission for `bundleID` stands, without prompting.
    public static func automationPermission(for bundleID: String) -> AutomationPermission {
        BrowserScripting.permission(for: bundleID, ask: false)
    }

    /// Show the system "calltap wants to control <browser>" prompt if the user
    /// has not answered yet, and return the answer. The browser must be running.
    public static func requestAutomationPermission(for bundleID: String) async -> AutomationPermission {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: BrowserScripting.permission(for: bundleID, ask: true))
            }
        }
    }

    /// Bundle IDs of the browsers whose tabs calltap can read through Apple Events.
    public static var scriptableBrowsers: [String] { BrowserScripting.dialects.keys.sorted() }

    // MARK: - Listeners (on `queue`)

    private func startOnQueue() throws {
        guard !running else { return }
        var address = CoreAudioProcesses.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.syncProcessListeners()
            self?.scheduleEmit()
        }
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
        guard status == noErr else { throw CoreAudioError(operation: "listen to ProcessObjectList", status: status) }
        listListener = listener
        running = true
        syncProcessListeners()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.emit() }
        timer.resume()
        self.timer = timer
    }

    /// Per-process IsRunningInput / IsRunningOutput listeners for every current process object.
    private func syncProcessListeners() {
        guard running else { return }
        let current = Set((try? CoreAudioProcesses.objectIDs()) ?? [])
        for (id, listener) in processListeners where !current.contains(id) {
            removeProcessListener(id, listener)
            processListeners[id] = nil
        }
        for id in current where processListeners[id] == nil {
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleEmit() }
            var added = false
            for selector in [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput] {
                var address = CoreAudioProcesses.address(selector)
                added = AudioObjectAddPropertyListenerBlock(id, &address, queue, listener) == noErr || added
            }
            if added { processListeners[id] = listener }
        }
    }

    private func removeProcessListener(_ id: AudioObjectID, _ listener: @escaping AudioObjectPropertyListenerBlock) {
        for selector in [kAudioProcessPropertyIsRunningInput, kAudioProcessPropertyIsRunningOutput] {
            var address = CoreAudioProcesses.address(selector)
            // The object may already be gone; nothing to undo then.
            _ = AudioObjectRemovePropertyListenerBlock(id, &address, queue, listener)
        }
    }

    private func tearDown() {
        timer?.cancel()
        timer = nil
        if let listListener {
            var address = CoreAudioProcesses.address(kAudioHardwarePropertyProcessObjectList)
            _ = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listListener)
        }
        listListener = nil
        for (id, listener) in processListeners { removeProcessListener(id, listener) }
        processListeners = [:]
        running = false
    }

    /// Coalesces bursts of property changes into one snapshot.
    private func scheduleEmit() {
        guard running, !emitPending else { return }
        emitPending = true
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.emitPending = false
            self?.emit()
        }
    }

    private func emit() {
        guard running else { return }
        do {
            continuation.yield(try makeSnapshot(readHintsNow: false))
        } catch {
            Log.detection.error("snapshot failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Snapshot

    private func makeSnapshot(readHintsNow: Bool) throws -> AudioSnapshot {
        let raws = try CoreAudioProcesses.objectIDs().compactMap(CoreAudioProcesses.read)
        let processes = shared.withLock { state in
            let live = Set(raws.map(\.pid))
            state.identities = state.identities.filter { live.contains($0.key) }
            return raws.map { raw in
                let identity = state.identities[raw.pid] ?? (ProcessTable.parentPID(of: raw.pid) ?? 0,
                                                             ProcessTable.displayName(of: raw.pid))
                state.identities[raw.pid] = identity
                return Self.makeInfo(raw, parentPID: identity.parentPID, name: identity.name)
            }
        }
        let relevantPIDs = Set(processes.map(\.pid)).union(processes.map(\.parentPID).filter { $0 > 1 })
        let assertions = PowerAssertions.read(for: relevantPIDs)

        var hints: [pid_t: [MeetingHint]] = [:]
        for (pid, list) in assertions {
            if let hint = MeetingHints.fromPowerAssertions(list) { hints[pid, default: []].append(hint) }
        }
        for (pids, hint) in browserHints(processes, readNow: readHintsNow) {
            for pid in pids { hints[pid, default: []].append(hint) }
        }
        return AudioSnapshot(time: clock.now, processes: processes,
                             screenSharingActive: ProcessTable.screenSharingActive(),
                             powerAssertions: assertions,
                             meetingHints: hints.compactMapValues(MeetingHints.strongest))
    }

    private static func makeInfo(_ raw: CoreAudioProcesses.Raw, parentPID: pid_t, name: String) -> AudioProcessInfo {
        AudioProcessInfo(objectID: raw.objectID, pid: raw.pid, parentPID: parentPID, bundleID: raw.bundleID,
                         name: name, isUsingMic: raw.isRunningInput, isOutputting: raw.isRunningOutput)
    }

    // MARK: - Browser hints (Apple Events, Accessibility)

    /// Hints for browsers whose own processes use the mic, keyed by every PID of that browser's family.
    private func browserHints(_ processes: [AudioProcessInfo], readNow: Bool) -> [(Set<pid_t>, MeetingHint)] {
        let (catalog, sources) = shared.withLock { ($0.catalog, $0.hintSources) }
        guard sources.appleEvents || sources.accessibility else { return [] }
        let now = clock.now
        return catalog.families(in: processes).compactMap { family in
            guard family.entry.kind == .browser, family.isUsingMic else { return nil }
            let bundleID = family.mainBundleID
            let hint: MeetingHint?
            if readNow {
                hint = readHint(bundleID, sources)
                shared.withLock { $0.hintCache[bundleID] = (now, hint) }
            } else {
                let cached = shared.withLock { $0.hintCache[bundleID] }
                if cached.map({ now - $0.time >= Self.hintLifetime }) ?? true { refreshHint(bundleID) }
                hint = cached?.hint
            }
            return hint.map { (family.pids, $0) }
        }
    }

    /// Reads the hint for `bundleID` on `hintQueue`, then emits a fresh snapshot.
    private func refreshHint(_ bundleID: String) {
        let start = shared.withLock { state in state.hintsInFlight.insert(bundleID).inserted }
        guard start else { return }
        hintQueue.async { [weak self] in
            guard let self else { return }
            let sources = self.hintSources
            let hint = self.readHint(bundleID, sources)
            let now = self.clock.now
            self.shared.withLock {
                $0.hintsInFlight.remove(bundleID)
                $0.hintCache[bundleID] = (now, hint)
            }
            self.queue.async { self.scheduleEmit() }
        }
    }

    private func readHint(_ bundleID: String, _ sources: BrowserHintSources) -> MeetingHint? {
        var hints: [MeetingHint] = []
        if sources.appleEvents {
            switch BrowserScripting.permission(for: bundleID, ask: false) {
            case .granted:
                if let hint = MeetingHints.fromTabURLs(BrowserScripting.tabURLs(bundleID: bundleID)) { hints.append(hint) }
            case .notDetermined:
                requestConsentOnce(bundleID)
            case .denied, .notRunning, .unavailable:
                break
            }
        }
        if sources.accessibility, BrowserAccessibility.isTrusted,
           let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier {
            let windows = BrowserAccessibility.windows(of: pid)
            if let hint = MeetingHints.fromWindows(titles: windows.titles, documents: windows.documents) { hints.append(hint) }
        }
        return MeetingHints.strongest(hints)
    }

    private func requestConsentOnce(_ bundleID: String) {
        let callback = shared.withLock { state -> (@Sendable (String) -> Void)? in
            guard state.consentRequested.insert(bundleID).inserted else { return nil }
            return state.onAutomationConsentNeeded
        }
        callback?(bundleID)
    }
}

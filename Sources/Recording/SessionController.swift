import AudioCapture
import CallTapCore
import Combine
import Detection
import Foundation
import Library

/// Owns the one live session: feeds `CallDetector`, drives the two
/// `TrackRecorder`s, writes the manifest, then hands the finished session to
/// the post-processing queue (§5.4, §6.3, §7). Everything the UI shows about
/// the live state is a `@Published` property here.
@MainActor
public final class SessionController: ObservableObject {
    public enum Mode: String, Codable, Sendable, CaseIterable { case ask, auto, manual }

    public struct Session: Sendable, Equatable, Identifiable {
        public let id: UUID
        public let target: CallTarget
        public let startedAt: Date
        public let folder: URL
        public init(id: UUID, target: CallTarget, startedAt: Date, folder: URL) {
            self.id = id
            self.target = target
            self.startedAt = startedAt
            self.folder = folder
        }
    }

    public enum State: Sendable, Equatable {
        /// Detection off (paused by the user, or not started).
        case idle
        /// Watching for calls.
        case listening
        /// Manual mode: a call was detected; waiting for the user to press Record.
        case detected(CallTarget)
        /// Ask mode: already recording, waiting up to `askTimeout` for Keep / Don't record.
        case pending(Session)
        case recording(Session)
        /// Closing files after a stop.
        case finishing
    }

    /// Ask mode keeps the recording when nobody answers within this time.
    public static let askTimeout: TimeInterval = 5

    @Published public private(set) var state: State = .idle
    /// Peak dBFS, refreshed once a second while recording; -120 = silence.
    @Published public private(set) var remoteLevel: Double = -120
    @Published public private(set) var micLevel: Double = -120
    /// Set while a track reports a problem; the UI shows it on the session and in the menu.
    @Published public private(set) var healthWarning: TrackHealth? = nil
    /// True once per launch when the remote track looks like a denied System Audio permission (§6.1 rule 7).
    @Published public var showSystemAudioAlert: Bool = false
    /// Last error the user should see (could not start a recording, etc.).
    @Published public var lastError: String? = nil
    /// Bundle ID of a browser whose tabs could tell a meeting from a video,
    /// once the user allows Automation for it (§6.2 hint 2). The app may ask
    /// with `AudioProcessMonitor.requestAutomationPermission(for:)`, then sets
    /// this back to nil. Raised at most once per browser per launch, and only
    /// while Settings › Browsers has Apple Events hints on.
    @Published public var automationConsentNeeded: String? = nil

    public let settings: SettingsStore
    /// The library. Replaced when Settings › General picks another folder,
    /// as soon as no call is being recorded; the queue follows.
    @Published public private(set) var store: SessionStore
    public let queue: PostProcessingQueue

    private let source: any SnapshotSource
    private let recorders: any TrackRecorderMaking
    private let makeDetector: DetectorFactory
    private let clock: any Clock
    private let hostTime: @Sendable () -> UInt64
    private let baseCatalog: AppCatalog

    private var catalog: AppCatalog
    private var detector: any CallDetecting
    private var detectorInputs: DetectorInputs
    private var latestSnapshot: AudioSnapshot?
    private var listening = false
    private var recoveredInterrupted = false
    private var monitorTask: Task<Void, Never>?
    private var live: LiveSession?
    /// Detected-but-not-recorded target in Manual mode, and when it was last active.
    private var detectedSince: TimeInterval = 0
    /// Apps the user stopped or skipped, kept quiet until they go idle so the
    /// call in progress does not start a new recording right away.
    private var quietUntilIdle: [String: TimeInterval] = [:]
    private var warnedNoPermission = false
    /// Serializes start/stop work so a stop never overlaps a start.
    private var chain: Task<Void, Never>?
    private var settingsObserver: AnyCancellable?
    /// The library folder Settings named last; only a change to it moves the
    /// library (the store a caller passes in may live elsewhere, e.g. in tests).
    private var libraryPath: String
    /// A library folder chosen while a call was being recorded; used once it ends.
    private var pendingLibraryRoot: URL?
    /// Snapshots and levels of the last minutes, for "Save detection trace".
    private var trace = DetectionTraceBuffer()
    private let levelInterval: Duration

    /// - Parameter catalog: the bundled catalog; the user's apps and "Never"
    ///   entries from Settings are merged in here, and again whenever they change.
    public convenience init(settings: SettingsStore, store: SessionStore, catalog: AppCatalog,
                            monitor: AudioProcessMonitor, queue: PostProcessingQueue) {
        self.init(settings: settings, store: store, catalog: catalog, source: monitor,
                  recorders: LiveTrackRecorders(), queue: queue, clock: SystemClock(),
                  hostTime: { HostTime.now }, makeDetector: { CallDetector(catalog: $0, tuning: $1) })
    }

    init(settings: SettingsStore, store: SessionStore, catalog: AppCatalog, source: any SnapshotSource,
         recorders: any TrackRecorderMaking, queue: PostProcessingQueue, clock: any Clock,
         hostTime: @escaping @Sendable () -> UInt64, makeDetector: @escaping DetectorFactory,
         levelInterval: Duration = .seconds(1)) {
        self.settings = settings
        self.store = store
        self.queue = queue
        self.source = source
        self.recorders = recorders
        self.makeDetector = makeDetector
        self.clock = clock
        self.hostTime = hostTime
        self.levelInterval = levelInterval
        self.libraryPath = settings.value.libraryPath
        self.baseCatalog = catalog
        let inputs = DetectorInputs(settings.value)
        self.detectorInputs = inputs
        self.catalog = inputs.catalog(from: catalog)
        self.detector = makeDetector(self.catalog, inputs.tuning)
        source.catalog = self.catalog
        source.hintSources = settings.value.hintSources
        source.onAutomationConsentNeeded = { [weak self] bundleID in
            Task { @MainActor in self?.automationConsentNeeded = bundleID }
        }
        settingsObserver = settings.$value.sink { [weak self] value in
            MainActor.assumeIsolated { self?.settingsChanged(value) }
        }
    }

    // MARK: - Public API

    /// Start watching for calls (also "Resume detection" in the menu). The
    /// first call also recovers sessions a crash left without an end.
    public func startListening() {
        listening = true
        // Recovery does not depend on detection: run it even if the monitor fails below.
        if !recoveredInterrupted {
            recoveredInterrupted = true
            serialize { await self.recoverInterruptedSessions() }
        }
        if monitorTask == nil {
            do {
                try source.start()
            } catch {
                listening = false
                lastError = String(localized: "Call detection could not start: \(error.localizedDescription)", bundle: .module)
                Log.session.error("monitor start failed: \(String(describing: error), privacy: .public)")
                return
            }
            let stream = source.snapshots
            monitorTask = Task { [weak self] in
                for await snapshot in stream {
                    guard let self else { return }
                    await self.serialized { await self.handle(snapshot) }
                }
            }
        }
        if live == nil, case .idle = state { state = .listening }
    }

    /// "Pause detection": no new recordings start. A recording in progress
    /// still ends by itself when the call ends. The monitor keeps running so
    /// the "Record…" menu stays current.
    public func stopListening() {
        listening = false
        switch state {
        case .listening, .detected: state = .idle
        default: break
        }
    }

    /// Record `target` now, whatever the start mode ("Record" in Manual mode, or the "Record…" menu).
    public func startManually(target: CallTarget) {
        serialize {
            guard self.live == nil else { return }
            self.quietUntilIdle[target.catalogID] = nil
            await self.begin(target: target, trigger: "manual", mode: .manual)
        }
    }

    /// Stop and keep the recording (it still goes to the Trash if shorter than the minimum).
    /// Applies to the session being recorded when the user asked, or, if none
    /// has started yet, to the one a pending start opens.
    public func stop() {
        let session = live?.session.id
        serialize {
            await self.finish(reason: StopReason.user.rawValue, discard: false, quietApp: true, onlySession: session)
        }
    }

    /// Stops a live recording and waits until both files are closed and the
    /// manifest is written. The app calls this before it quits, so quitting
    /// mid-call keeps a complete recording instead of relying on crash recovery.
    public func stopAndWait() async {
        guard let session = live?.session.id else { return }
        await serialized {
            await self.finish(reason: StopReason.user.rawValue, discard: false, quietApp: false, onlySession: session)
        }
    }

    /// The user confirmed in Ask mode.
    public func keep() { keep(userChose: true) }

    /// `userChose` is false when the Ask countdown ran out with no answer:
    /// that recording is still trashed if it ends shorter than the minimum.
    private func keep(userChose: Bool) {
        guard case .pending(let session) = state, live?.session.id == session.id else { return }
        live?.askDeadline = nil
        if userChose { live?.userChose = true }
        state = .recording(session)
    }

    /// The user skipped: stop and move the folder to the Trash.
    /// Like `stop()`, it never reaches a session that started after the user answered.
    public func discard() {
        let session = live?.session.id
        serialize {
            await self.finish(reason: DiscardReason.userSkipped.rawValue, discard: true, quietApp: true,
                              onlySession: session)
        }
    }

    /// Discard and add a per-app deny entry.
    public func neverForApp() {
        let catalogID: String?
        if let live {
            catalogID = live.session.target.catalogID
        } else if case .detected(let target) = state {
            catalogID = target.catalogID
        } else {
            catalogID = nil
        }
        guard let catalogID else { return }
        settings.value.deniedApps.insert(catalogID)
        if live != nil {
            discard()
        } else {
            state = listening ? .listening : .idle
        }
    }

    /// Apps that could be recorded right now (menu "Record…" submenu): every
    /// running catalog app with an audio object in the latest snapshot, idle
    /// or not (the user decides).
    public func recordableApps() -> [CallTarget] {
        guard let processes = latestSnapshot?.processes ?? (try? source.processesNow()) else { return [] }
        let me = getpid()
        return catalog.recordableTargets(in: processes.filter { $0.pid != me })
    }

    /// Writes the last minutes of detection input (snapshots and once-a-second
    /// levels) as a JSONL trace, the format `calltap detect --replay` reads, so
    /// a wrong start or stop can be reproduced from a bug report.
    public func saveDetectionTrace(to url: URL) throws {
        try trace.write(to: url)
    }

    /// Turns prototype recordings in `folder` into library sessions in place
    /// (`LegacyImporter`, §12), naming apps from the catalog. Never moves audio.
    /// `dryRun` reports what would be imported without writing anything.
    public func importLegacy(from folder: URL, dryRun: Bool = false) async throws -> LegacyImporter.Report {
        let catalog = baseCatalog.merged(userApps: detectorInputs.userApps, denied: [])
        return try await LegacyImporter.importFolders(in: folder, resolveApp: { LegacyApps.identity(for: $0, in: catalog) },
                                                      dryRun: dryRun)
    }

    // MARK: - Detection loop

    /// Evaluates one snapshot. Internal so tests can feed scripted snapshots.
    func handle(_ snapshot: AudioSnapshot) async {
        latestSnapshot = snapshot
        let now = clock.now
        let active = Set(TapTargetResolver.activeTargets(in: snapshot, catalog: catalog).map(\.catalogID))
        updateQuietApps(active: active, now: now)
        clearStaleDetection(active: active, now: now)

        let seen = applyHintToggles(snapshot)
        trace.record(seen)
        if listening || live != nil {
            let actions = detector.step(seen, recording: live?.detectorState)
            for action in actions { await apply(action) }
        }
        autoKeepIfDue()
    }

    private func apply(_ action: DetectorAction) async {
        switch action {
        case .startRecording(let target, let trigger):
            guard listening, live == nil, quietUntilIdle[target.catalogID] == nil else { return }
            switch settings.value.startMode {
            case .manual:
                if case .detected = state {} else { detectedSince = clock.now }
                state = .detected(target)
            case .ask:
                await begin(target: target, trigger: trigger, mode: .ask)
            case .auto:
                await begin(target: target, trigger: trigger, mode: .auto)
            }
        case .stopRecording(.tooShort), .discardRecording(.tooShort):
            // The detector judges length only; a recording the user started
            // or kept is never trashed for it (see `finish`).
            let kept = live?.userChose == true
            await finish(reason: kept ? StopReason.callEnded.rawValue : StopReason.tooShort.rawValue,
                         discard: !kept, quietApp: false)
        case .stopRecording(let reason):
            await finish(reason: reason.rawValue, discard: false, quietApp: false)
        case .discardRecording(let reason):
            await finish(reason: reason.rawValue, discard: true, quietApp: reason == .userSkipped)
        case .suppress(let bundleID):
            Log.detection.info("suppressed \(bundleID, privacy: .public)")
        case .unsuppress(let bundleID):
            Log.detection.info("unsuppressed \(bundleID, privacy: .public)")
        case .warnNoPermission:
            flagSuspectNoPermission()
        }
    }

    /// Drops hints from sources the user switched off in Settings › Browsers.
    private func applyHintToggles(_ s: AudioSnapshot) -> AudioSnapshot {
        let value = settings.value
        guard !value.browserAppleEventsHints || !value.browserAccessibilityHints else { return s }
        let hints = s.meetingHints.filter { _, hint in
            let source: MeetingHint.HintSource
            switch hint {
            case .meeting(let s, _), .notAMeeting(let s, _): source = s
            }
            switch source {
            case .powerAssertion: return true
            case .appleEvents: return value.browserAppleEventsHints
            case .accessibility: return value.browserAccessibilityHints
            }
        }
        return AudioSnapshot(time: s.time, processes: s.processes, screenSharingActive: s.screenSharingActive,
                             powerAssertions: s.powerAssertions, meetingHints: hints)
    }

    private func updateQuietApps(active: Set<String>, now: TimeInterval) {
        let idleLimit = detectorInputs.tuning.idleLimit
        for (id, lastActive) in quietUntilIdle {
            if active.contains(id) {
                quietUntilIdle[id] = now
            } else if now - lastActive >= idleLimit {
                quietUntilIdle[id] = nil
            }
        }
    }

    /// Manual mode: forget a detected call once its app has been idle for the stop window.
    private func clearStaleDetection(active: Set<String>, now: TimeInterval) {
        guard case .detected(let target) = state else { return }
        if active.contains(target.catalogID) {
            detectedSince = now
        } else if now - detectedSince >= detectorInputs.tuning.idleLimit {
            state = listening ? .listening : .idle
        }
    }

    // MARK: - Starting and stopping

    private func begin(target: CallTarget, trigger: String, mode: DetectionInfo.StartMode) async {
        guard live == nil else { return }
        let startedAt = Date()
        let folder: SessionFolder
        do {
            folder = try await store.create(app: target.appName, bundleID: target.bundleID,
                                            detection: DetectionInfo(mode: mode, trigger: trigger),
                                            startedAt: startedAt)
        } catch {
            report(String(localized: "Could not create the session folder: \(error.localizedDescription)", bundle: .module), error)
            return
        }

        let t0 = hostTime()
        let remote: any TrackRecording
        do {
            remote = try recorders.makeRemote(targets: tapTargets(for: target),
                                              url: folder.url.appendingPathComponent(TrackFile.remote),
                                              t0: t0)
        } catch {
            report(String(localized: "Could not record \(target.appName): \(error.localizedDescription)", bundle: .module), error)
            try? await store.trash(folder.id)
            return
        }
        var flags: Set<String> = []
        var tracks = [TrackEntry(name: .remote, file: TrackFile.remote)]
        let mic: (any TrackRecording)?
        do {
            mic = try recorders.makeMicrophone(url: folder.url.appendingPathComponent(TrackFile.mic), t0: t0)
            tracks.append(TrackEntry(name: .mic, file: TrackFile.mic))
        } catch {
            mic = nil
            flags.insert(HealthFlag.micUnavailable)
            report(String(localized: "Recording only the other side: the microphone could not be opened (\(error.localizedDescription)).", bundle: .module), error)
        }
        // Name the files in the manifest now, so a crash leaves a session that points at its audio.
        let named = tracks
        try? await store.update(folder.id) { $0.tracks = named }
        await queue.setPaused(true)

        let session = Session(id: folder.id, target: target, startedAt: startedAt, folder: folder.url)
        var newLive = LiveSession(session: session, remote: remote, mic: mic, startedMono: clock.now,
                                  healthFlags: flags)
        newLive.userChose = trigger == "manual"
        newLive.streamTasks = observe(remote, track: .remote, session: session.id)
            + (mic.map { observe($0, track: .mic, session: session.id) } ?? [])
        let interval = levelInterval
        newLive.streamTasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                self.levelTick(session: session.id)
            }
        })
        if mode == .ask {
            newLive.askDeadline = clock.now + Self.askTimeout
            newLive.streamTasks.append(Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.askTimeout + 0.05))
                guard let self else { return }
                await self.serialized { self.autoKeepIfDue() }
            })
        }
        live = newLive
        remoteLevel = -120
        micLevel = -120
        healthWarning = nil
        state = mode == .ask ? .pending(session) : .recording(session)
        Log.session.info("recording \(target.appName, privacy: .public) (\(trigger, privacy: .public), \(mode.rawValue, privacy: .public))")
    }

    /// Stops both tracks at one host time, completes the manifest, then trashes
    /// or enqueues the session. `quietApp` keeps its app from restarting a
    /// recording until it goes idle (the user said stop or skip). With
    /// `onlySession`, a different session (the one meant has already ended and
    /// another started meanwhile) is left alone.
    private func finish(reason: String, discard: Bool, quietApp: Bool, onlySession: UUID? = nil) async {
        guard let ending = live else { return }
        if let onlySession, ending.session.id != onlySession { return }
        live = nil
        state = .finishing
        ending.streamTasks.forEach { $0.cancel() }

        let stopAt = hostTime()
        let remote = ending.remote, mic = ending.mic
        let (remoteStats, micStats) = await Task.detached {
            (remote.stop(at: stopAt), mic?.stop(at: stopAt))
        }.value

        let length = clock.now - ending.startedMono
        // A recording the user started or explicitly kept is never trashed for length.
        let tooShort = !discard && !ending.userChose && length < settings.value.minKeepSeconds
        let stopReason = tooShort ? StopReason.tooShort.rawValue : reason
        let tracks = [TrackEntry(remoteStats, name: .remote, file: TrackFile.remote, fallbackDuration: length)]
            + (micStats.map { [TrackEntry($0, name: .mic, file: TrackFile.mic, fallbackDuration: length)] } ?? [])
        let flags = ending.healthFlags.sorted()
        let endedAt = Date()
        let id = ending.session.id
        do {
            try await store.update(id) { m in
                m.endedAt = endedAt
                m.tracks = tracks
                m.detection.stopReason = stopReason
                m.detection.healthFlags = flags
            }
        } catch {
            report(String(localized: "Could not save the session: \(error.localizedDescription)", bundle: .module), error)
        }

        if discard || tooShort {
            do { try await store.trash(id) } catch {
                report(String(localized: "Could not move the recording to the Trash: \(error.localizedDescription)", bundle: .module), error)
            }
        } else {
            await queue.enqueue(id)
        }
        await queue.setPaused(false)

        if quietApp { quietUntilIdle[ending.session.target.catalogID] = clock.now }
        remoteLevel = -120
        micLevel = -120
        healthWarning = nil
        state = listening ? .listening : .idle
        await applyPendingLibrary()
        Log.session.info("session ended: \(stopReason, privacy: .public)\(discard || tooShort ? " (trashed)" : "", privacy: .public)")
    }

    private func autoKeepIfDue() {
        guard let deadline = live?.askDeadline, clock.now >= deadline else { return }
        keep(userChose: false)
    }

    /// Re-reads the target's objects from the live process list on every
    /// remote rebuild (§5.2), with the same tap rule detection used.
    private func tapTargets(for target: CallTarget) -> TapTargets {
        let catalog = self.catalog
        let entry = catalog.apps.first { $0.id == target.catalogID }
        let source = self.source
        return TapTargets(
            objectIDs: target.objectIDs,
            bundleIDs: entry?.tapRule == .bundle ? entry?.bundleIDs ?? [] : [],
            resolve: {
                TapTargetResolver.currentObjectIDs(for: target, catalog: catalog, processes: source.processesNow)
            })
    }

    // MARK: - Levels and health

    private func observe(_ recorder: any TrackRecording, track: TrackEntry.Name, session: UUID) -> [Task<Void, Never>] {
        let levels = recorder.levels, health = recorder.health
        return [
            Task { [weak self] in
                for await db in levels { self?.levelArrived(db, track: track, session: session) }
            },
            Task { [weak self] in
                for await h in health { self?.healthArrived(h, track: track, session: session) }
            },
        ]
    }

    /// Internal so tests can push levels without a real track.
    func levelArrived(_ db: Double, track: TrackEntry.Name, session: UUID) {
        guard live?.session.id == session else { return }
        switch track {
        case .mic:
            micLevel = db
        case .remote:
            remoteLevel = db
            if db > detectorInputs.tuning.soundDB {
                live?.remoteEverHadSound = true
                live?.lastRemoteSoundAt = clock.now
            }
        }
    }

    /// Once a second while recording: hands the latest levels to the detector
    /// (its silence rules need a steady beat even when a track stops
    /// delivering) and to the detection trace. Internal so tests can drive it.
    func levelTick(session: UUID) {
        guard let live, live.session.id == session else { return }
        let sample = LevelSample(time: clock.now, remoteDB: remoteLevel, micDB: micLevel, health: live.remoteHealth)
        detector.observeLevels(remoteDB: sample.remoteDB, micDB: sample.micDB, health: sample.health, at: sample.time)
        trace.record(sample)
    }

    /// Internal so tests can push health events without a real track.
    func healthArrived(_ health: TrackHealth, track: TrackEntry.Name, session: UUID) {
        guard live?.session.id == session else { return }
        if track == .remote { live?.remoteHealth = health }
        switch health {
        case .ok: break
        case .rebuilt(let reason):
            Log.session.info("\(track.rawValue, privacy: .public) track rebuilt: \(reason.rawValue, privacy: .public)")
        case .suspectNoPermission:
            flagSuspectNoPermission()
        }
    }

    /// §6.1 rule 7: mark the session and show the System Audio alert once per launch.
    private func flagSuspectNoPermission() {
        if live != nil {
            live?.suspectNoPermission = true
            live?.healthFlags.insert(HealthFlag.suspectNoPermission)
            healthWarning = .suspectNoPermission
        }
        if !warnedNoPermission {
            warnedNoPermission = true
            showSystemAudioAlert = true
        }
    }

    // MARK: - Settings

    private func settingsChanged(_ value: CallTapSettings) {
        if source.hintSources != value.hintSources { source.hintSources = value.hintSources }
        if value.libraryPath != libraryPath {
            libraryPath = value.libraryPath
            libraryFolderChanged(to: value.libraryURL)
        }
        let inputs = DetectorInputs(value)
        guard inputs != detectorInputs else { return }
        detectorInputs = inputs
        catalog = inputs.catalog(from: baseCatalog)
        source.catalog = catalog
        detector = makeDetector(catalog, inputs.tuning)
        Log.detection.info("detector rebuilt for new settings")
    }

    // MARK: - Library folder

    /// A new folder takes effect at once when no call is being recorded,
    /// otherwise when the call ends; the session in progress stays where it started.
    private func libraryFolderChanged(to root: URL) {
        pendingLibraryRoot = root
        serialize { await self.applyPendingLibrary() }
    }

    private func applyPendingLibrary() async {
        guard live == nil, let root = pendingLibraryRoot else { return }
        pendingLibraryRoot = nil
        guard root.standardizedFileURL != store.root.standardizedFileURL else { return }
        let newStore = SessionStore(root: root, trasher: store.trasher)
        store = newStore
        await queue.setStore(newStore)
        Log.library.info("library folder is now \(root.path, privacy: .private)")
        if recoveredInterrupted { await recoverInterruptedSessions() }
    }

    // MARK: - Recovery

    /// Sessions with no end time were cut off by a crash or a forced quit:
    /// close them out from their files and send them through post-processing.
    func recoverInterruptedSessions() async {
        let current = live?.session.id
        guard let manifests = try? await store.all() else { return }
        for manifest in manifests where manifest.endedAt == nil && manifest.id != current {
            guard let folder = try? await store.folder(for: manifest.id) else { continue }
            let ended = Self.lastWrite(in: folder.url) ?? manifest.startedAt
            do {
                try await store.update(manifest.id) { m in
                    m.endedAt = ended
                    m.detection.stopReason = m.detection.stopReason ?? HealthFlag.interrupted
                    if !m.detection.healthFlags.contains(HealthFlag.interrupted) {
                        m.detection.healthFlags.append(HealthFlag.interrupted)
                    }
                }
                await queue.enqueue(manifest.id)
                Log.session.info("recovered interrupted session \(manifest.id, privacy: .public)")
            } catch {
                Log.session.error("could not recover \(manifest.id, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
    }

    private static func lastWrite(in folder: URL) -> Date? {
        [TrackFile.remote, TrackFile.mic].compactMap {
            try? folder.appendingPathComponent($0).resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
        }.max()
    }

    // MARK: - Plumbing

    private func report(_ message: String, _ error: any Error) {
        lastError = message
        Log.session.error("\(message, privacy: .public) [\(String(describing: error), privacy: .public)]")
    }

    /// Runs `work` after everything queued before it, and waits for it.
    private func serialized(_ work: @escaping @MainActor () async -> Void) async {
        serialize(work)
        await chain?.value
    }

    private func serialize(_ work: @escaping @MainActor () async -> Void) {
        let previous = chain
        chain = Task {
            await previous?.value
            await work()
        }
    }

    /// Waits until all queued start/stop work has finished. For tests.
    func settle() async {
        while let current = chain {
            await current.value
            if chain == current { return }
        }
    }
}

/// File names of the two tracks while recording (CAF, crash-safe; §5.2).
enum TrackFile {
    static let remote = "remote.caf"
    static let mic = "mic.caf"
}

/// Values written to `DetectionInfo.healthFlags` by recording. Library adds
/// `emptyTrack.<track>` on legacy import; compression refusals go in
/// `TrackEntry.compressionError`, not here.
enum HealthFlag {
    static let suspectNoPermission = "suspectNoPermission"
    static let micUnavailable = "micUnavailable"
    static let interrupted = "interrupted"
}

/// The parts of Settings the detector is built from; a change rebuilds it.
private struct DetectorInputs: Equatable {
    var userApps: [AppCatalog.Entry]
    var deniedApps: Set<String>
    var tuning: DetectorTuning

    init(_ s: CallTapSettings) {
        userApps = s.userApps
        deniedApps = s.deniedApps
        tuning = s.effectiveTuning
    }

    func catalog(from base: AppCatalog) -> AppCatalog {
        base.merged(userApps: userApps, denied: deniedApps)
    }
}

/// The session being recorded, with what detection needs to know about it.
private struct LiveSession {
    let session: SessionController.Session
    let remote: any TrackRecording
    let mic: (any TrackRecording)?
    /// `Clock` time at start; the length check and detector use it.
    let startedMono: TimeInterval
    var healthFlags: Set<String>
    /// The user started it (Record…) or pressed Keep: exempt from the minimum length.
    var userChose = false
    var remoteEverHadSound = false
    var lastRemoteSoundAt: TimeInterval?
    var suspectNoPermission = false
    var remoteHealth: TrackHealth = .ok
    /// Ask mode: when the recording is kept without an answer.
    var askDeadline: TimeInterval?
    var streamTasks: [Task<Void, Never>] = []

    init(session: SessionController.Session, remote: any TrackRecording, mic: (any TrackRecording)?,
         startedMono: TimeInterval, healthFlags: Set<String>) {
        self.session = session
        self.remote = remote
        self.mic = mic
        self.startedMono = startedMono
        self.healthFlags = healthFlags
    }

    var detectorState: RecordingState {
        RecordingState(target: session.target, startedAt: startedMono, remoteEverHadSound: remoteEverHadSound,
                       lastRemoteSoundAt: lastRemoteSoundAt, suspectNoPermission: suspectNoPermission)
    }
}

extension TrackEntry {
    /// The manifest entry for a finished CAF track. Several input devices
    /// (the mic switched mid-call) are listed in order, joined by " → ".
    public init(_ stats: TrackStats, name: Name, file: String, fallbackDuration: Double) {
        self.init(name: name, file: file, duration: stats.duration > 0 ? stats.duration : fallbackDuration,
                  peakDB: stats.peakDB, codec: .caf,
                  inputDevice: stats.inputDevices.isEmpty ? nil : stats.inputDevices.joined(separator: " → "),
                  filledSilenceSeconds: stats.filledSilenceSeconds, rebuilds: stats.rebuilds)
    }
}

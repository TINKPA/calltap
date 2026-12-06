# calltap — Architecture Spec (v1, open-source macOS app)

Status: draft v3, 2026-12-03 (v1 + Phase 1 research + Phase 3 integration, see
`docs/research/PHASE1.md`). This is the contract the build phase works from.
Every module below is written against the interfaces in §5; anything not in
this file is up to the module's author, anything in it changes only by
editing this file first.

"calltap" is the **working name** only; see §1 Name.

---

## 1. What we are building

A native macOS menu-bar app that notices when you are on a call (FaceTime,
WeChat, Zoom, Teams, an iPhone call relayed to the Mac, a meeting in the
browser…) and records it as **two aligned tracks**: the other side (the
calling app's audio output, via a Core Audio process tap) and you (the
microphone). After the call it transcribes both tracks on-device, labels the
speakers "Me" / "Them" for free (one track each), and writes a summary with
the Mac's own on-device model. Nothing leaves the machine.

Distributed as open source on GitHub, MIT license. Audience: technical users
who are fine approving an unnotarized app once.

### Decisions already made

| Topic | Decision |
|---|---|
| Distribution | Open source, GitHub. No paid tier, no license keys. |
| Signing | **No Apple Developer ID, no notarization.** Releases are signed with one stable self-signed certificate (§9). First launch needs System Settings › Privacy & Security › **Open Anyway** plus a password, once per install (Control-click › Open stopped working in macOS 15). Updates through Sparkle or `brew upgrade` carry the approval and TCC grants forward because the new build satisfies the old designated requirement. |
| Install / update | Signed DMG on GitHub Releases; our own Homebrew tap (official homebrew/cask refuses apps that fail Gatekeeper); Sparkle 2 (EdDSA-signed appcast). |
| Transcription | Apple on-device speech: `SpeechAnalyzer` + `SpeechTranscriber` (macOS 26+). Other engines (WhisperKit, Seed-ASR) are later plug-ins behind the same protocol. |
| Summary | Apple Foundation Models, on-device model only (macOS 26+). |
| Recording start | Default **Ask** mode (§6.3). Auto and Manual selectable. |
| Browser meetings | In scope for v1 (§6.2). |
| Personal integration | Through two generic features only: user-chosen library folder and a post-session hook script. No personal paths in the repo. |
| UI language | English first, Simplified Chinese localization shipped. |
| Name | **calltap** (decided by the author, 2026-12-03). The project is free, non-commercial open source, so the CALLTAP US trademark (Class 9, a commercial call-recorder app) is accepted as a low risk; if its holder ever objects, rename then. An unrelated two-commit repo `pablocaviglia-uy/calltap` (no license, Oct 2026) shares the name; the README says plainly that this is a different project. Bundle ID `io.github.tinkpa.calltap`. |

### Non-goals for v1

Cloud anything; iOS; recording two calls at once; editing audio; speaker
separation within one track (three people on the remote side stay "Them");
private APIs, with one exception: the System Audio Recording permission
(`kTCCServiceAudioCapture`) has no public read API, so `SystemAudioPermission`
loads the TCC SPI (`TCCAccessPreflight` / `TCCAccessRequest`) with `dlopen`
for a preflight, as AudioCap does. When the SPI is missing it answers
`.unknown`, and the public-API self-test (§8 Onboarding) is the fallback and
the final word.

---

## 2. Platform floor

| Feature | Needs |
|---|---|
| Recording (process tap, aggregate device) | **macOS 14.4** (API exists in 14.2, but Apple's sample and every reference project target 14.4 and 14.2–14.3 behaviour is unverified) |
| Tap auto-restore across app restarts (`bundleIDs`, `isProcessRestoreEnabled`) | macOS 26; older systems re-resolve targets on rebuild |
| Transcription (`SpeechAnalyzer` + `SpeechTranscriber`) | macOS 26. 45 locales incl. zh-CN, zh-TW, zh-HK, yue-CN, en-*. Model downloaded by the app via `AssetInventory` (English model ≈ 380 MB) |
| Transcription, wider languages (`DictationTranscriber`) | macOS 26. 54 locales (adds ru, nl, pl, th, vi, tr, uk, ar…) |
| Transcription on 14.4–15 (`SFSpeechRecognizer`, on-device) | Only languages whose Dictation asset the user installed in System Settings (usually English; **Chinese typically not**, and apps cannot trigger that download). Shown as "limited" in Settings |
| Summary (Foundation Models) | macOS 26 + Apple Intelligence enabled. Context 4096 tokens on 26.x, 8192 on 27+; `tokenCount(for:)` from 26.4 |

Minimum deployment target: **macOS 14.4**. Features above it degrade with a
visible "needs macOS 26" note, never a crash. On macOS 26 code paths, use
only `AVAudioFile` input or `AnalyzerInput(buffer:)` for speech;
`AssetInputSequenceProvider`, `AnalyzerInputConverter` and
`Options(ignoresResourceLimits:)` are macOS 27-only.

---

## 3. What carries over from the prototype

The prototype (`calltap.swift` 617 lines, `calltap_dash.py` 707 lines) is
the reference implementation. Its behaviour was paid for with real
incidents; each becomes a regression test (§10).

Keep, port in spirit:

- `AlignedWriter` — places each buffer by host time from a shared `t0`,
  fills gaps with silence, pads both tracks to the same stop time. Fixes
  the remote track being shorter than the call (11-24, 57 min call, 29 min
  remote).
- `TapRecorder` — tap + private aggregate device on the default output;
  rebuild on default-output change (debounced 0.5 s); re-resolve the
  target's audio objects on rebuild. **Extended** (§5.2): the stall rule
  now also catches all-zero buffers, and rebuilds also trigger on sample
  rate / stream format changes of the output device.
- `MicRecorder` — reinstall the input tap on `AVAudioEngineConfigurationChange`
  (debounced 0.5 s), verify by write heartbeat after 1.2 s, retry up to 6
  times, convert to the file's fixed format if the device format changed.
- Detection rules from the dashboard (§6.1), including every special case,
  **except** the `webkit.gpu` entry in its infra blacklist, which makes
  Safari meetings undetectable (§6.2).
- Compression: CAF while recording (crash-safe), AAC after; delete the CAF
  only after durations match.

Replace:

- Python dashboard polling `calltap list` over a subprocess → in-process
  `AudioProcessMonitor` with property listeners plus a 1 s safety poll.
- ffmpeg/ffprobe → AVFoundation (`AVAudioFile` read + `AVAssetWriter` AAC).
  No GPL/LGPL binaries shipped.
- `~/CallTap` hard-coded root → user-chosen library folder.
- Per-request `afinfo`/`ffmpeg` scans for the library list → durations and
  levels stored in `session.json` once.
- launchd agent → app's own Login Item (`SMAppService.mainApp`).
- File writes inside the audio IO block → lock-free ring buffer drained on
  a writer queue; the IO block only copies samples and the host time.

---

## 4. Repository layout

One Swift package for all logic, one thin Xcode app target on top. Logic in
the package is testable with `swift test` on CI without a GUI.

```
calltap/
├── Package.swift
├── Sources/
│   ├── CallTapCore/          shared types: AudioProcessInfo, SessionManifest, Clock, Log
│   ├── AudioCapture/         ProcessTapRecorder, MicRecorder, AlignedWriter, RingBuffer, FormatConverter
│   ├── Detection/            AudioProcessMonitor (live), CallDetector (pure), AppCatalog, MeetingHints
│   ├── Recording/            SessionController (start/stop/discard, ties capture + detection + storage)
│   ├── Library/              SessionStore (folders + session.json), Compressor, LegacyImporter
│   ├── Transcription/        Transcriber protocol, SpeechTranscriberEngine, DictationEngine, LegacySpeechEngine, TranscriptMerger
│   ├── Summary/              Summarizer protocol, FoundationModelsSummarizer
│   ├── Hooks/                PostSessionHook runner
│   └── calltap-cli/          `calltap list | record | process | detect --replay | import | assertions | catalog | transcribe` (debug tool, ships in the app bundle)
├── Tests/                    one test target per module; Detection has the incident fixtures
├── App/                      Xcode project: SwiftUI menu bar, prompt panel, Library window, Settings, Onboarding, Sparkle
├── Packaging/                sign.sh, make-dmg.sh, appcast generation, Homebrew cask template, entitlements.plist
├── docs/                     this file, INSTALL.md, PRIVACY.md, CONSENT.md, SIGNING.md, CONTRIBUTING.md, THIRD_PARTY.md
└── .github/workflows/        ci.yml (build + test), release.yml (sign, DMG, appcast, tap bump)
```

Dependency direction (no cycles): `CallTapCore` ← `AudioCapture`,
`Detection`, `Library`, `Transcription`, `Summary`, `Hooks` ← `Recording`
← `App` / `calltap-cli`. Only `App` imports Sparkle.

Code provenance: do not copy code from GPL/AGPL or unlicensed projects.
Permissively licensed references (AudioCap BSD-2, MIT and Apache-2.0
projects listed in `docs/research/PHASE1.md` R5) may be consulted and are
credited in `docs/THIRD_PARTY.md` when an idea or snippet is used.

---

## 5. Module contracts

Signatures are the contract; bodies are illustrative. All public types are
`Sendable`. Long-running work is `async`; audio callbacks never block on
actors, locks or file I/O.

### 5.1 CallTapCore

```swift
public struct AudioProcessInfo: Sendable, Hashable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let parentPID: pid_t        // needed to attribute Chromium helpers to their browser
    public let bundleID: String        // may be "" for CLI processes
    public let name: String            // NSRunningApplication.localizedName or ""
    public let isUsingMic: Bool        // kAudioProcessPropertyIsRunningInput
    public let isOutputting: Bool      // kAudioProcessPropertyIsRunningOutput
}

public struct AudioSnapshot: Sendable {
    public let time: TimeInterval          // monotonic seconds
    public let processes: [AudioProcessInfo]
    public let screenSharingActive: Bool
    public let powerAssertions: [pid_t: [PowerAssertion]]  // IOPMCopyAssertionsByProcess, name + id
    public let meetingHints: [pid_t: MeetingHint]          // §6.2, empty when unknown
}

public protocol Clock: Sendable { var now: TimeInterval { get } }   // injectable for tests
```

### 5.2 AudioCapture

```swift
public final class TrackRecorder {           // one per track
    public static func remote(targets: TapTargets, url: URL, t0: UInt64) throws -> TrackRecorder
    public static func microphone(url: URL, t0: UInt64) throws -> TrackRecorder
    public var levels: AsyncStream<Double> { get }   // peak dBFS once per second; -120 = digital silence
    public var health: AsyncStream<TrackHealth> { get }  // .ok, .rebuilt(reason), .suspectNoPermission
    public func stop(at hostTime: UInt64) -> TrackStats   // pads to hostTime, closes file
}
public struct TapTargets: Sendable {          // explicit object IDs; resolve() re-reads them on rebuild
    public let objectIDs: [AudioObjectID]
    public let bundleIDs: [String]            // used for isProcessRestoreEnabled on macOS 26+
    public let resolve: @Sendable () -> [AudioObjectID]
}
public struct TrackStats: Sendable, Codable {
    duration, filledSilenceSeconds, rebuilds, rebuildReasons, peakDB
    inputDevices: [String]                  // mic: every device used, in order of first use; [] for remote
}
```

Files are CAF, Float32, the source's sample rate, fixed at open, and at most
2 channels (the tap is a stereo mixdown; a multichannel interface is cut to
its first two so a 32-channel device does not write 6 MB/s). Each track's IO
block only copies into a lock-free ring; a writer queue drains it every
100 ms, aligned to the shared `t0`.

Tap rules:

- Always set `isPrivate = true` and `muteBehavior = .unmuted` explicitly
  (defaults differ by OS; a public tap is visible to every process). On
  macOS 26+ also set `bundleIDs` and `isProcessRestoreEnabled = true` for
  single-process apps. For browsers always pass explicit object IDs
  (`bundleIDs` matching is exact and misses helper processes).
- **Stall rule (extended):** while the target reports
  `IsRunningOutput = 1`, if for 3 s either no buffers arrived **or every
  buffer was exact digital zero**, do a full rebuild: stop, destroy IO
  proc, destroy aggregate, destroy tap, recreate. macOS 26/27 taps are
  known to deliver all-zero buffers after Bluetooth A2DP↔HFP switches,
  sample-rate changes and long uptime; the prototype's watchdog misses
  this.
- Also rebuild on `kAudioDevicePropertyNominalSampleRate` or stream-format
  change of the aggregate's main sub-device, not only on default-output
  change. Every 10 s compare the delivered frame rate with the declared
  rate; a mismatch is a rebuild reason.
- **Permission health:** if the remote track stays exact zero for 60 s while
  the target is outputting and one rebuild did not help, emit
  `.suspectNoPermission`. A denied system-audio permission produces exactly
  this (every call returns `noErr`, buffers are zeros) and there is no
  public API to read the permission.

Mic rules ("do no harm" to the call itself):

- The mic is read straight from the HAL (an IO proc on the input device),
  not `AVAudioEngine`. Never change any device's sample rate, format or
  volume.
- Exception: while another process runs a VoiceProcessingIO unit on the
  built-in mic (a Phone/FaceTime call through avconferenced, a browser or
  meeting app), the audio server adds channels to the mic's input stream and
  a plain IO proc reads only the noise floor (measured on a real call:
  −64 dB, jumping to speech level the moment the call ended). Then the mic
  is read through our own VoiceProcessingIO unit (`VoiceProcessingInputIO`:
  input only, silent output, least ducking), as Firefox does (Mozilla bug
  1910888); concurrent units work and the call keeps its input (checked
  with a stand-in holder process). Detected as "built-in transport and more
  than one input channel"; a call that starts mid-recording arrives as a
  stream-format change, and the rebuild switches path.
- `InputDeviceChooser` picks the device: the default input, unless it is a
  wireless device no other process is capturing from (opening it would
  force the user's headset from A2DP into HFP); then the built-in mic, a
  wired one, or a wireless one already in use. Nothing safe → the track
  records silence until something is.
- A device switch (default input changed, the device died, or the
  once-a-second poll finds the chooser now prefers another device, at most
  every 5 s) rebuilds the track and is reported as
  `.rebuilt(.inputDeviceChanged)`. Every device used is listed in
  `TrackStats.inputDevices`; Recording writes them into the mic track's
  `TrackEntry.inputDevice`, joined with " → " when there were several.

Debug hook `simulateStall()` and `simulateZeros()` replace the prototype's
`SIGUSR1`.

### 5.3 Detection

```swift
public enum DetectorAction: Sendable, Equatable {
    case startRecording(target: CallTarget)
    case stopRecording(reason: StopReason)            // .callEnded, .remoteSilentLong, .tooShort
    case discardRecording(reason: DiscardReason)      // .falsePositiveScreenSharing, .userSkipped, .tooShort
    case suppress(bundleID: String), unsuppress(bundleID: String)
}

public struct CallDetector: Sendable {                // pure: no I/O, no clocks
    public init(catalog: AppCatalog, tuning: DetectorTuning = .default)
    public mutating func step(_ s: AudioSnapshot, recording: RecordingState?) -> [DetectorAction]
    public mutating func observeLevels(remoteDB: Double, micDB: Double, health: TrackHealth, at: TimeInterval)
}

public final class AudioProcessMonitor {              // live side
    public var snapshots: AsyncStream<AudioSnapshot> { get }
}
```

`AppCatalog` is data, not code: a bundled JSON file listing call apps,
their tap target rule, whether mic alone counts (`micAloneStarts`), the
infra processes to ignore, and per-user deny entries ("Never for this
app"). Users can add apps in Settings; the file is the single place to add
a new app. Tap target rules:

| Kind | Rule |
|---|---|
| App | one bundle ID (FaceTime → `com.apple.avconferenced`, Zoom → `us.zoom.xos`, WeChat → `com.tencent.xinWeChat`) |
| Chromium browser (Chrome, Edge, Arc, Brave) | every process object whose parent PID is the browser's main PID (in practice the `*.helper` AudioService) |
| Safari | `com.apple.WebKit.GPU` objects whose localized name starts with Safari's localized name ("Safari Graphics and Media") |
| Firefox | parent process `org.mozilla.firefox` (unverified, §14) |

`callservicesd` is infra (its own audio object plays ringtones). iPhone
calls relayed via Continuity are expected to run in `avconferenced` and so
are caught by the FaceTime rule; label them "Phone" when
`com.apple.mobilephone` is running.

`TapTargetResolver` (Detection, beside `AppCatalog`) applies these rules to a
process list. Detection, the "Record…" menu (`AppCatalog.recordableTargets`:
every running catalog app with an audio object, idle or not), manual starts,
the CLI and the remote track's rebuilds all use it, so they group processes
the same way. `TapTargets.resolve` re-resolves from
`AudioProcessMonitor.currentProcesses()` (no browser hints, so it is cheap)
and falls back to the original objects when the app has none right now.

Catalog entries carry `verified`: true only after a real call on a real Mac
confirmed the tap (today FaceTime/Continuity and Zoom, macOS 27). Every other
entry, and every app a user adds, is `verified: false`; `calltap catalog`
marks them "(unverified)".

`calltap detect --replay <jsonl>` runs `DetectionTrace.replay` over a
detection trace and prints actions — the tool for reproducing a bug report.
A trace line is an `AudioSnapshot` plus the once-a-second `LevelSample`s that
arrived before it (fed to `observeLevels` first); the incident fixtures use
the same format, and the app's "Save detection trace" writes the last 15
minutes of it (`SessionController.saveDetectionTrace(to:)`).

### 5.4 Recording

```swift
@MainActor public final class SessionController: ObservableObject {
    public enum Mode: String, Codable { case ask, auto, manual }
    @Published public private(set) var state: State   // .idle, .pending(Session), .recording(Session), .finishing
    public func startManually(target: CallTarget)
    public func stop()
    public func keep()            // user confirmed in Ask mode
    public func discard()         // user skipped: stop + move folder to Trash
    public func neverForApp()     // discard + add per-app deny entry
}
```

Owns the one live session, feeds `CallDetector`, writes the manifest, then
hands the finished session to the post-processing queue (§7). Sessions
shorter than `minKeepSeconds` (default 20 s) go to the Trash with reason
`.tooShort`, unless the user started the recording or chose Keep: those are
kept whatever their length, even when the detector reports `.tooShort`.

Settings reach the live parts without a relaunch: the merged catalog (user
apps added, "Never" apps removed) rebuilds the detector and goes to
`AudioProcessMonitor.catalog`; Settings › Browsers sets
`monitor.hintSources`; a browser that needs the Automation prompt raises
`automationConsentNeeded` for the UI (the monitor never prompts). While
recording, `observeLevels` gets the latest levels once a second, even when a
track stops delivering. A new library folder swaps `store` as soon as no call
is being recorded (otherwise when it ends); the queue keeps finishing earlier
sessions in the library they were recorded into. `importLegacy(from:)` runs
`LegacyImporter` with catalog names and returns its report.

### 5.5 Library

```swift
public struct SessionManifest: Codable, Sendable {
    var schema: Int                        // 1
    var id: UUID
    var app: String, bundleID: String      // "Zoom", "us.zoom.xos"
    var startedAt: Date, endedAt: Date?
    var tracks: [TrackEntry]               // name ("remote"/"mic"), file, duration, peakDB, codec, input device,
                                           // filledSilenceSeconds, rebuilds, compressionError
    var detection: DetectionInfo           // mode, trigger rule, stop reason, health flags
    var transcript: ArtifactStatus         // .pending / .done(file, engine, locale) / .failed(msg) / .unavailable(reason)
    var summary: ArtifactStatus
    var hook: HookStatus?
    var userTitle: String?, tags: [String]
}
public actor SessionStore {
    public init(root: URL)
    public func create(app: String, bundleID: String) throws -> SessionFolder
    public func all() async throws -> [SessionManifest]      // reads manifests only, never audio
    public func manifest(for id: UUID) throws -> SessionManifest
    public func update(_ id: UUID, _ change: (inout SessionManifest) -> Void) throws
    public func trash(_ id: UUID) throws                      // FileManager.trashItem, never delete
}
```

Folder: `<root>/<yyyy-MM-dd HHmm> <App>/` containing `remote.caf|m4a`,
`mic.caf|m4a`, `session.json`, `transcript.md`, `transcript.json` (the merged
`Transcript`: summaries and retries read it, the Library uses its exact times
for click-to-seek), `summary.md`. The manifest is the source of truth; the
folder name is for humans. Everything reads manifests through the store
(`manifest(for:)`), never `session.json` directly. `LegacyImporter` turns
prototype folders (`<query>-<ISO time>/`) into this shape in place by
writing a manifest; it never moves audio, and `dryRun` only reports.

`detection.healthFlags` values: `suspectNoPermission` (§6.1 rule 7),
`micUnavailable` (only the remote side was recorded), `interrupted` (closed
out after a crash), `emptyTrack.<track>` (legacy import: that file holds no
audio).

Compression (`Compressor.compressSession`): after the session ends and the
CAF has been idle 2 min (`Failure.notSettled` until then; the queue retries
later without holding up other sessions), encode remote → AAC stereo 96 kbps,
mic → AAC mono 64 kbps (multichannel mic arrays mixed down). Replace the CAF
only if durations match within max(0.5 s, 0.1 %); otherwise keep the CAF and
put the reason in that track's `compressionError` (cleared by a later
success). CAF goes to the Trash, not deleted. Header-only CAFs (≤ 4 KB) are
skipped.

### 5.6 Transcription

```swift
public protocol Transcriber: Sendable {
    static var id: String { get }                              // "apple.speechtranscriber", stored as the transcript's engine
    func availability(locale: Locale) async -> Availability    // .ready / .needsDownload / .unsupported(reason)
    func prepare(locale: Locale) async throws                  // triggers the model download when needed
    func prepare(locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws  // same, 0…1 for Settings
    func transcribe(_ audio: URL, locale: Locale) -> AsyncThrowingStream<Segment, Error>
}
public struct Segment: Sendable, Codable { start: Double, end: Double, text: String, confidence: Float? }
public enum TranscriptMerger {
    public static func merge(me: [Segment], them: [Segment]) -> Transcript   // interleave by time, label speakers
}
```

Engines, chosen per locale:

1. **`SpeechTranscriberEngine`** (default, macOS 26+). `SpeechAnalyzer(inputAudioFile:modules:finishAfterFile: true)`
   on the whole file, no chunking (a 60-minute file took 13.7 s in Phase 1,
   sentence-sized results, timestamps within 2 s). `attributeOptions:
   [.audioTimeRange, .transcriptionConfidence]`. Reads `remote.caf/.m4a`
   and `mic.caf/.m4a` directly.
2. **`DictationEngine`** (macOS 26+): `DictationTranscriber`, only for
   locales `SpeechTranscriber` lacks. Its results can span ~2 minutes;
   split them into segments on run-level `audioTimeRange` at sentence
   punctuation.
3. **`LegacySpeechEngine`** (14.4–15): `SFSpeechRecognizer` with
   `requiresOnDeviceRecognition`, `addsPunctuation`, always chunked into
   ≤ 55 s pieces split at silence, one request per chunk, timestamps offset
   by chunk start (a single request on a long file returned only the last
   utterance). Available only where `supportsOnDeviceRecognition` is true.

Availability: `.unsupported` when `supportedLocale(equivalentTo:)` is nil;
`.ready` when the locale is installed or
`AssetInventory.assetInstallationRequest(supporting:)` returns nil; otherwise
`.needsDownload`, and `prepare(locale:progress:)` calls
`downloadAndInstall()`, polling the request's `Progress`. Do **not** use
`AssetInventory.status(forModules:)` as the ready test (it reported
`.supported` for an installed model). Asking for an installation request
silently **reserves** the locale, one of only `maximumReservedLocales` (5):
`availability` releases a reservation it created just by asking, and
`prepare` releases the oldest reservation when all slots are taken. Nothing
downloads a model except `prepare`, which only Settings calls.

Locale: Settings default plus per-session override, given a region before
the engine sees it (`LocaleCatalog.withRegion`: the user's own region when
the language matches, else the language's likely one) and then resolved
with `SpeechTranscriber.supportedLocale(equivalentTo:)`; bare "en" would
otherwise resolve to en-AU or en-NZ. There is no public on-device
spoken-language identification; v1 does not auto-detect. Reasons and errors
shown to the user are localized (English, Simplified Chinese) in the module.

Permissions: ship `NSSpeechRecognitionUsageDescription`, but do not ask at
onboarding — on-device recognition ran without authorization in Phase 1
(CLI; to be confirmed for the bundled app, §14). Call
`requestAuthorization` only if a transcription fails as not authorized.

`TranscriptMerger`: trim whitespace, drop empty segments, interleave by
start time. **Echo suppression:** a Me segment whose normalized text
overlaps a Them segment within ±1.5 s by ≥ 80 % of tokens is dropped
(speakerphone re-captures the remote side); the count goes in the manifest.
Output `transcript.md`:

```
## 14:03 · Zoom · 57 min
**Them** [00:00:04] …
**Me** [00:00:09] …
```

### 5.7 Summary

```swift
public protocol Summarizer: Sendable {
    func availability() async -> Availability   // maps .deviceNotEligible / .appleIntelligenceNotEnabled / .modelNotReady
    func summarize(_ t: Transcript, locale: Locale) async throws -> SessionSummary   // title, bullets, action items
}
// FoundationModelsSummarizer.engineID == "apple.foundationmodels", stored as the summary's engine
```

`FoundationModelsSummarizer` uses `SystemLanguageModel.default` (on-device)
only — never the Private Cloud Compute model — with guided generation into
the `Summary` struct. Chunk by `contextSize` (4096 on 26.x, 8192 on 27+)
minus instructions, schema and an output reserve of ~1500 tokens; measure
with `tokenCount(for:)` on 26.4+, otherwise estimate 0.6 tokens per CJK
character and 1.4 per English word. Map-reduce over chunks; on
`contextSizeExceeded` re-split and retry. The summary is written in the
language most of the transcript is in (detected per utterance with
`NLLanguageRecognizer`, the transcription locale as fallback). An action item
whose owner the call made clear reads `Owner: task` (`Me`, `Them` or a
name), so the owner survives in `summary.md` without a second field.

Output `summary.md`: `# title`, `## Key points`, `## Action items` as
`- [ ]` items, with the two section headings in the summary's language
(`## 要点` / `## 待办事项` for Chinese); `SessionSummary(markdown:)` reads
either back. Its title becomes the session's display title unless the user
renamed it.

### 5.8 Hooks

One user-chosen executable, run after transcript and summary finish (or
fail). Contract:

- argv: none. Working directory: the session folder.
- stdin: `session.json` contents.
- env: `CALLTAP_SESSION_DIR`, `CALLTAP_SESSION_ID`, `CALLTAP_EVENT=session.finished`
  (prefix `io.github.tinkpa.calltap`).
- timeout 120 s, then SIGTERM to the hook's whole process group and SIGKILL
  5 s later; exit code (128 + signal number when killed by a signal, the
  shell convention), last 4 KB of stderr and duration go into the manifest's
  `hook`. A hook that cannot start (missing, not executable, no `#!` line)
  records the reason there with no exit code. Never retried automatically; a
  "Run hook again" button is in the session's context menu.

This is how the author's own system (iCloud folder, life log) connects;
the repo ships one example script in `docs/examples/`.

---

## 6. Detection rules

### 6.1 Rules ported from the prototype

A snapshot is evaluated about once a second (event-driven, with a 1 s poll
as a floor).

1. **Mic gate.** Some process other than calltap itself is using the mic.
2. **Candidate.** A process that matches an `AppCatalog` call app, is not
   infra and not denied by the user, and is either outputting, or using
   the mic **and** its entry has `micAloneStarts: true`.
   - FaceTime (`avconferenced`, also Continuity phone calls) and meeting
     apps: `micAloneStarts: true`. FaceTime often shows mic-in-use with
     output `-`; all-muted meetings have no output.
   - Chat apps with voice input / hold-to-talk (WeChat, Telegram, WhatsApp,
     Feishu/Lark, DingTalk): `false`. Mic alone there was 32 false
     recordings, 11-06 → 11-21.
   - Any app not in the catalog never starts a recording. Starting on
     "anything outputting" recorded videos (88 sessions, 7.6 GB).
3. **Start** when 1 and 2 hold continuously for 1.5 s.
4. **Continue** while the target is outputting or using the mic.
5. **Stop** after 6 s with neither. Exception: if within those 6 s the same
   app starts a new call (its in-call power-assertion IDs changed, e.g.
   Teams back-to-back calls), close the old session and start a new one.
6. **Screen Sharing guard** (only when Screen Sharing is running and the
   target is `avconferenced`): remote track below −80 dBFS for the first
   90 s → stop and discard; had sound, then silent 10 min → stop and keep.
   Then suppress that app until it outputs or releases the mic. Without
   Screen Sharing, silence never stops a recording (one person talking in a
   muted Zoom is normal). **Never discard** a session flagged
   `.suspectNoPermission` — exact zeros may mean a denied permission, not a
   false positive.
7. **Permission health.** On `.suspectNoPermission` (§5.2) show a one-time
   alert pointing to System Settings › Privacy & Security › Screen & System
   Audio Recording, and mark the session.

All thresholds live in `DetectorTuning`, not in code.

### 6.2 Browser meetings (new)

Browsers are catalogued with `kind: browser` and the tap target rules in
§5.3. (The prototype's infra blacklist contained `webkit.gpu`, which made
Safari meetings impossible to detect; that entry is not ported.)

Base rule, needs no permission: a browser becomes a candidate only when its
own audio processes are both using the mic and outputting, for 3 s.

Hints adjust that, in order of preference:

1. **Power assertions** (no permission, `IOPMCopyAssertionsByProcess`): a
   Chromium-family browser holding a `NoIdleSleepAssertion` named
   "WebRTC has active PeerConnections" → meeting hint, start at 1.5 s.
   "Playing audio" / "Video Wake Lock" alone → not-a-meeting hint.
   Safari has no equivalent.
2. **Apple Events** (Automation permission, one prompt per browser, asked
   lazily the first time that browser becomes a candidate; preflight with
   `AEDeterminePermissionToAutomateTarget(askUserIfNeeded: false)`): read
   the URL of all tabs in Safari, Chrome, Edge, Brave, Arc; a tab on
   meet.google.com, teams.microsoft.com, *.zoom.us/wc, app.slack.com
   huddles, etc. is a meeting hint.
3. **Accessibility** (opt-in toggle "Better browser detection"): window
   titles via AX; also covers Firefox.

Known limit, stated in the README: tapping a browser records all its tabs.

### 6.3 Start modes

- **Ask** (default): on detection, recording **starts immediately** (so
  the first words are not lost) and a small non-activating panel of our
  own appears top-right: "Recording Zoom call — Keep / Don't record /
  Never for this app" (title adapts: "Call", "Meeting", "Huddle"). The
  same choice is the first item in the menu-bar menu. A system
  notification is used only if the panel cannot be shown (Focus modes hide
  notifications). No answer in 5 s → kept. Clicking the panel body is not
  an answer.
- **Auto**: as the prototype, with a passive "Recording" panel that fades.
- **Manual**: detection only shows "Call detected — Record".

The menu bar icon is always visibly different while recording.

---

## 7. Post-processing pipeline

`finished → compress → transcribe (two tracks in parallel) → merge → summarize → hook`

A persistent queue (`queue.json` in Application Support) so a quit or crash
resumes. One session at a time; transcription runs at background QoS and
pauses while a call is being recorded. Each step updates the manifest; the
Library UI shows step state and offers "Retry", which re-runs only the
failed step and the steps after it. Re-transcribing never overwrites: the
previous `transcript.md` / `summary.md` go to the Trash only after the new
ones are written. A session whose audio is still being written waits
(`notBefore` in `queue.json`) while later sessions go ahead. `calltap process
<session-dir>` runs the same pipeline on one closed session from a terminal.

---

## 8. App (UI)

- **Menu bar extra**: state (idle / listening / recording with timer and
  two live level meters), Start/Stop, pending Keep/Don't-record choice,
  last 5 sessions, Open Library, Settings, Quit.
- **Prompt panel**: §6.3.
- **Library window**: session list (title, app, time, duration, transcript
  state, health warnings), detail pane with two-track player (mute/solo per
  track, synced position), transcript with click-to-seek, summary, Reveal
  in Finder, Re-transcribe, Run hook again, Move to Trash.
- **Settings**: General (start mode, launch at login, library folder,
  minimum length), Apps (catalog toggles, per-app deny list, add app),
  Browsers (Automation / Accessibility hint toggles), Transcription
  (engine, locale, model download with progress), Summary (on/off), Hook
  (choose script, test run), Updates, Advanced (thresholds, check
  permissions, export diagnostics).
- **Onboarding** (runs after the user got past Gatekeeper, so Gatekeeper
  itself is explained in the README, DMG background and release notes, not
  here): microphone; **system audio** via a public-API self-test — a
  private muted tap on calltap's own process plus a 0.5 s quiet tone; the
  `AudioDeviceStart` shows the prompt and non-zero samples prove the grant
  (re-runnable from Settings › Check permissions); notifications; the
  recording-consent notice linking `docs/CONSENT.md`; library folder; the
  transcription model download for the chosen locale.

---

## 9. Build, signing, release

- Bundle ID `io.github.tinkpa.calltap`; dev builds use `<…>.dev` and a
  **separate** local self-signed cert (two identities under one bundle ID
  confuse TCC). Hardened runtime on.
- Info.plist: `NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription`
  (typed by hand; not in Xcode's list), `NSSpeechRecognitionUsageDescription`,
  `NSAppleEventsUsageDescription`, Sparkle `SUPublicEDKey`, `SUFeedURL`,
  `SUEnableAutomaticChecks = NO` until the onboarding opt-in.
- Entitlements: `com.apple.security.device.audio-input` (hardened runtime
  silently denies the mic without it), `com.apple.security.automation.apple-events`.
  Nothing else; no `disable-library-validation`.
- **Stable signing.** One self-signed code-signing certificate "calltap
  Release", 30-year validity, keyUsage digitalSignature, EKU codeSigning.
  The designated requirement is then
  `identifier "<bundle id>" and certificate leaf = H"<cert SHA-1>"` —
  verified identical across builds in Phase 1. TCC and Sparkle both check
  updates against it, so grants and updates carry over. Re-issuing the
  cert or changing the bundle ID resets every user's grants: never do
  either. The cert SHA-1 and the DR go in `docs/SIGNING.md`; `release.yml`
  fails if the built DR differs. The cert private key and the Sparkle EdDSA
  key are each kept in two places (GitHub secret + the author's own vault)
  and are created by the author, not by an agent.
- `codesign --force --options runtime --timestamp --keychain <kc> -s <cert SHA-1>`,
  inside-out (Sparkle's XPC services, Autoupdate, Updater.app, framework,
  then the app). Never `--deep`; never `-o library` (library validation
  refuses every dylib in a process with no Team ID, even ones signed with
  our own cert).
- `release.yml` on a `v*` tag: universal build, keychain recipe (p12
  exported with `openssl pkcs12 -legacy`; absolute `$RUNNER_TEMP` keychain;
  `set-key-partition-list` before codesign; `delete-keychain` in an
  `if: always()` step), sign, DMG, Sparkle appcast, GitHub Release, bump
  the cask in `tinkpa/homebrew-tap`. The cask has `caveats` explaining Open
  Anyway and must not strip quarantine itself (`--no-quarantine` no longer
  exists in Homebrew).
- `ci.yml` on every push/PR: `swift build`, `swift test`, app build, lint.
  Audio-device tests are skipped on CI and run locally.
- `docs/INSTALL.md`: move the app to /Applications before first launch
  (an app run from the DMG or Downloads is translocated and Sparkle updates
  fail silently; an iCloud-synced folder breaks the signature), then the
  Open Anyway steps; optional `xattr -dr com.apple.quarantine` for those
  who prefer it.

---

## 10. Testing

- **Detection** — table tests from real incidents, each as a JSONL
  snapshot fixture: FaceTime mic-only start; WeChat voice input (no
  start); WeChat real call (start on output); Chrome video + mic elsewhere
  (no start); Chrome Meet with WebRTC assertion (start at 1.5 s); Safari
  Meet via WebKit.GPU (start); Zoom all muted (start, no silence stop);
  Screen Sharing 12 h (discard at 90 s); Screen Sharing after a real call
  (keep, stop at 10 min); exact-zero remote with permission suspect (never
  discarded); Teams back-to-back calls (two sessions); app restart mid-call
  (re-resolve, no split); tone blips without mic (no start); 8 s call
  (trashed as too short).
- **AlignedWriter / RingBuffer** — synthetic buffers with gaps and jitter;
  both tracks end at the same frame count; IO block never allocates.
- **Capture** — local-only tests with `afplay` as a tap target and
  `simulateStall()` / `simulateZeros()`.
- **Library** — manifest round-trip, legacy import, compression refusal on
  duration mismatch, trash-not-delete.
- **Transcription** — fixture audio generated with `say` (English +
  Mandarin) checked in; word-error rate printed, not asserted. Merger unit
  tests for echo suppression and empty segments.
- **Manual release checklist** (people, real calls): FaceTime, WeChat,
  Zoom, Teams, browser Meet in Chrome and Safari, an iPhone call via
  Continuity; AirPods connect/disconnect and headphones ↔ speakers
  mid-call; first-run permissions; then (a) install vN, grant mic, system
  audio, speech; update to vN+1 via Sparkle; all grants kept, no Gatekeeper
  dialog; (b) the same via `brew upgrade --cask`; (c) `codesign -d -r-`
  equals `docs/SIGNING.md`.

---

## 11. Privacy and consent

- No network except Sparkle's update check, which is opt-in at onboarding,
  and Apple's own speech-model download through `AssetInventory`. No
  analytics. `docs/PRIVACY.md` says exactly this.
- `docs/CONSENT.md`: plain summary of one-party vs all-party consent (US
  states, EU, China), not legal advice; the user is responsible.
- Ask mode (§6.3) is the default partly for this reason.

---

## 12. Migration for the author's own setup

The old launchd recorder keeps running until the app has handled several
real calls. Then: point the app's library at the existing recordings
folder, run `LegacyImporter`, set the hook to the life-log script, unload
the LaunchAgent, and reset the prototype's TCC rows (it is ad-hoc signed,
so its grants were tied to one exact build anyway).

Publishing: a **new public repository** with fresh history under the final
name. The private prototype repo stays private (its history has personal
paths and email). Making anything public waits for the author's go-ahead.

---

## 13. Build phases

| Phase | Who | Agents | Output |
|---|---|---|---|
| 0 | main session | — | done (2026-12-03) — this spec; `Package.swift` with every module in §4, the §5 types, stubs that throw `NotImplemented`, 20 passing smoke tests, `ci.yml`, `Packaging/entitlements.plist` |
| 1 | research workflow | 4 | done — `docs/research/PHASE1.md` |
| 2 | build workflow, one worktree per module | 6–7 | AudioCapture · Detection (+fixtures) · Library (+Compressor, Importer) · Transcription · Summary + Hooks · App UI · Packaging/CI |
| 3 | review workflow | 4–6 | adversarial review per module, integration pass, spec drift check |
| 4 | the author | — | the checks in §14 and §10's manual checklist |

Phase 2 starts only after Phase 0's skeleton compiles, so each agent builds
against real types, not prose. The bundle ID prefix lives in one constant
(`CallTapIdentity`).

Phase 0 deviations from the §5 sketches (the code is now the contract):

- `SessionManifest`, `Transcript`, `Segment`, `ArtifactStatus`,
  `HookStatus`, `TrackHealth`, `CallTarget` and `Availability` live in
  `CallTapCore`, because several leaf modules need them and leaves may only
  depend on Core.
- `Availability.needsDownload` carries no `Progress`; download progress is
  reported by `prepare()`'s engine, not by the availability check.
- The summary type is `SessionSummary`, not `Summary`, which would shadow the
  `Summary` module.
- `SessionStore.create` takes the `DetectionInfo` and start date, so the
  manifest is complete from its first write; `update`'s closure is `@Sendable`.
- `DetectorAction.startRecording` carries the trigger rule name, and there is
  a `.warnNoPermission` action for §6.1 rule 7.
- Already real, not stubs: `SessionStore` (create / all / update / trash),
  `AppCatalog` loading, merging and lookup, `MeetingHints.fromPowerAssertions`,
  `TranscriptMerger.merge` without echo suppression, the token estimate, and
  the hook environment.
- Every catalog entry has `verified: false` until a real call confirms it
  (§14); bundle IDs not taken from the prototype are best guesses.

---

### Behaviour settled during review (Phase 4)

- A browser meeting hint (WebRTC assertion or a meeting tab) only shortens the
  start wait to 1.5 s; the browser must still be using the mic itself.
- A manual recording of an idle app is not stopped by the 6 s idle rule until
  that app has been active once or quits.
- Recordings the user started (Record…) or kept (Keep) are exempt from
  `minKeepSeconds`.
- Quitting the app mid-call stops the session cleanly
  (`SessionController.stopAndWait()` from `applicationShouldTerminate`);
  crash recovery remains for real crashes.
- Detection starts only after onboarding's consent step on first run.
- Manifest decoding fills defaults for missing keys; diagnostics export
  redacts titles, tags and hook stderr.

---

## 14. Open items that need a person or a real call

Live checks done on 2026-12-04 with the installed ad-hoc build:

- Real detection end to end: a stand-in app (user-added catalog entry,
  mic open + speech playing) was detected in 1.5 s, the Ask panel showed,
  both tracks recorded (remote peak −1.8 dBFS, built-in mic), the call
  ended on `callEnded`, then AAC, transcript (16 echo segments dropped) and
  an Apple Intelligence summary were produced.
- Microphone "Allow…" raises the system prompt with our usage string.
- System Audio "Allow…" queues behind an open prompt and shows "Testing…".
- Notifications "Allow…" posts macOS's Allow banner in Notification
  Center (usernoted log); the API reports denied until it is answered, so
  the row then says where to click Allow.
- Speech Recognition, Safari Automation and Accessibility "Allow…" each
  reached the system: tccd logged AUTHREQ_PROMPTING for
  kTCCServiceSpeechRecognition, and the Automation and Accessibility
  prompts appeared on screen.
- Notifications, once denied: the row shows "Not allowed" with "Open System
  Settings", which lands on CallTap's own page in Notifications.
- Launch at Login: `SMAppService.mainApp` reports `.notFound` until the app
  has registered once, even from ~/Applications, so `.notFound` now maps to
  "Off" with a switch. Turning it on in General showed "On"; turning it off
  showed "Off" again.
- System Audio: after "Allow…" the self-test captured −26 dB while
  `TCCAccessPreflight` kept answering "not asked", so the row stayed on
  "Not asked yet". A passed test now outranks "not asked" (a denied
  preflight still wins).
- Every ad-hoc rebuild changes the code signature, so macOS forgets the
  Microphone grant and asks again. A release certificate (§9) ends this.
- First real Phone call (Continuity, answered on the Mac, 2026-12-04) was
  not recorded. `avconferenced` did open mic and output, but the app was
  deaf: a `sample` showed all 14 cooperative-pool threads parked in
  `AEDeterminePermissionToAutomateTarget`. With Safari and Chrome
  Automation prompts left unanswered, that call blocks even with
  `ask: false`, and the Permissions refresh started a new one every few
  seconds from a `Task.detached` until the pool ran dry; the snapshot
  consumer and the controller never ran again, so no recording and no log.
  Every Automation check now goes through `AutomationPermissionGate`: its
  own GCD queue, one call in flight per browser, callers give up after 3 s
  (the row then says "Waiting"). After the fix the blocked calls sit on
  `automation-check` threads only, and a simulated FaceTime call recorded,
  compressed and transcribed end to end with the prompts still open.
- A call kept on the iPhone (not answered on the Mac) never reaches the
  Mac's audio: `callservicesd` only gets relay status messages. Nothing to
  record there, by design.


Decisions for the author:

- Creating the release certificate and the Sparkle EdDSA key pair (§9).
- Whether to let the app download the zh-CN speech model on this Mac now,
  so Mandarin accuracy can be measured (it is a system-wide asset install).

Checks during real use (the author at the console):

- Mandarin accuracy of `SpeechTranscriber` vs `DictationTranscriber` on a
  real call recording, and the zh-CN model's download size.
- The system-audio self-test from a signed .app: prompt at
  `AudioDeviceStart`; denial gives exact zeros with `noErr`.
- TCC grants (mic, system audio, speech) survive an update signed with the
  same cert — expected from the DR result, proven only by a real update.
- Speech recognition really needs no authorization from the bundled app.
- Continuity: during a relayed iPhone call, `calltap list` shows
  `avconferenced` with mic and output, and tapping it records the other
  side.
- Safari Meet: the WebKit.GPU process shows mic + output; its localized
  name in a Chinese system locale.
- Chrome Meet: the AudioService helper shows mic input; `pmset -g
  assertions` shows "WebRTC has active PeerConnections". Same for Edge and
  Arc if installed.
- Teams / Zoom in-call power assertions and their IDs (for the
  back-to-back rule).
- AirPods A2DP↔HFP switch mid-call reproduces the zero-buffer tap, to
  confirm the extended stall rule.
- Gatekeeper's Open Anyway flow and `brew upgrade` behaviour on an
  unnotarized self-signed release.
- macOS 14.4 on a VM: process properties and the system-audio prompt.

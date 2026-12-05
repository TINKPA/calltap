# CallTap app — UI test script

Every control on every screen, what it should do, and how to check it.
Identifiers are `accessibilityIdentifier`s (usable from XCUITest, the
Accessibility Inspector, computer-use tools or `scripts/uitest/axdrive`,
which presses them by id: see `scripts/uitest/README.md`). Every control
has its own id, containers use `.accessibilityContainer(_:)` so their id
never lands on their children, and `axdrive dupes` must report no duplicate
or leaked id on any screen.

## Setup

```sh
Packaging/build-app.sh --debug
open build/CallTap.app                        # normal launch
open build/CallTap.app --args --demo-prompt ask   # also: passive, detected
open build/CallTap.app --args --show settings.advanced
open build/CallTap.app --args --simulate-call us.zoom.xos 30 2   # debug builds only
build/CallTap.app/Contents/MacOS/CallTap --snapshot /tmp/calltap-snap
log stream --predicate 'subsystem == "io.github.tinkpa.calltap"'   # /usr/bin/log in zsh
```

- `--snapshot <dir>` renders every screen and permission state (light/dark,
  en/zh-Hans) to `<dir>/<lang>/*.png`, and 2×2 contact sheets to `<dir>/sheets/`.
  It never touches settings, the library or permissions.
- `--demo-prompt <variant>` shows the prompt panel with a sample Zoom call;
  its buttons only close it. Use it to check the panel's real look (Liquid Glass
  on macOS 26+, material before).
- `--simulate-call <bundle ID> [seconds=60] [delay=2]` (debug builds only;
  release builds do not contain it): the app seems to be in a call from
  `delay` s after launch for `seconds`. Detection, prompt, menu, library and
  queue run for real; only the process list and the recorders are scripted
  (a quiet tone), so nothing is tapped and no permission prompt can appear.
  Set `startMode` first to see the Ask, Auto or Manual variant.
- `--show <screen>` opens one window at launch: `library`,
  `library.<session UUID>` (that session selected), `onboarding`, `settings`,
  `settings.<tab>` (`general`, `permissions`, `apps`, `browsers`,
  `transcription`, `summary`, `hook`, `updates`, `advanced`). Unknown names
  are logged and ignored.
- A test library: write the settings blob before launch, e.g.
  `defaults write io.github.tinkpa.calltap io.github.tinkpa.calltap.settings -data <hex of {"libraryPath":"/tmp/lib","onboardingCompleted":true}>`;
  missing keys keep their defaults. Remove it afterwards with
  `defaults delete io.github.tinkpa.calltap io.github.tinkpa.calltap.settings`.
- The log shows `app started, library <folder>`, every state change
  (`state listening`, `state recording Zoom`, …), every permission change
  (`permissions: microphone=allowed …`) and speech model downloads.
- Chinese UI: `open build/CallTap.app --args -AppleLanguages "(zh-Hans)"`.
- Fresh first run: `defaults delete io.github.tinkpa.calltap` (removes only
  CallTap's own preferences).
- The app runs the real pipeline (`SessionController.live()`): once
  onboarding is done, detection starts at launch, so the menu shows
  "Listening for calls" within a second. On a first run nothing is detected
  until `onboarding.finish` (the menu shows "Detection paused" until then).

## 1. Menu bar extra

Icon: `waveform.circle` (listening), `pause.circle` (paused), `phone.circle.fill`
(manual: call detected), red `record.circle.fill` while recording or asking.
Click it; a window-style menu (300 pt) opens. AXPress on the status item
does nothing for a `MenuBarExtra(.window)`: automation needs a real click
(`axdrive menu`), with the menu bar visible (not a full-screen space).

| Control | Identifier | Expected |
|---|---|---|
| Detection switch | `menu.detectionToggle` | Off → status "Detection paused", icon pause; on → "Listening for calls". Turned off during a recording, it stays off and the recording continues until the call ends. |
| Status block | `menu.status` | Title + subtitle by mode; while recording: "Recording Zoom · 12:04" timer ticking each second, two meters `menu.meter.remote` (Them) / `menu.meter.mic` (Me). |
| Keep / Don't Record / Never for This App | `menu.keep`, `menu.discard`, `menu.never` | Only in Ask-mode pending state; call `keep()` / `discard()` / `neverForApp()`. Never adds the app to Settings › Apps › Never recorded. |
| Record (detected) | `menu.recordDetected` | Manual mode only; starts recording the detected app. |
| Finish setup | `menu.finishSetup` | Only while the Welcome window has not been finished (detection never starts before it). Click → menu closes, Welcome opens. |
| Permission warning rows | `menu.permissionWarning.<id>` | One per missing required permission (microphone, systemAudio). Click → menu closes, Settings opens on Permissions. |
| Health warning | `menu.healthWarning` | Shown when the remote track looks like a denied System Audio permission; click → Settings › Permissions. |
| Last error | `menu.lastError` | Text of `SessionController.lastError`. |
| Record… | `menu.record` | Expands inline (chevron rotates) to `menu.record.<catalogID>` rows, or `menu.record.empty` "No call app is using audio right now." Works while detection is paused. Disabled while finishing. |
| Stop Recording | `menu.stop` | Replaces Record… while recording; stops. |
| Timer | `menu.timer` | While recording: elapsed time, ticking each second. |
| Recent rows | `menu.recent.<uuid>` | Last 5 sessions: icon, title, "Dec 2 at 8:16 AM · 44m", orange warning triangle (tooltip lists warnings), processing icon (spinner while working, red `exclamationmark.circle.fill` when processing failed). Click → Library opens with it selected. |
| Open Library | `menu.openLibrary` | Opens/fronts the Library window. |
| Settings… | `menu.settings` | Opens Settings. |
| Check for Updates… | `menu.checkForUpdates` | Starts Sparkle and checks (network). |
| Quit CallTap | `menu.quit` | Quits. |

## 2. Prompt panel

Top-right of the active screen, floats over full-screen apps, never takes focus
(`prompt.window`, content `prompt.panel`).

| Variant | Controls | Expected |
|---|---|---|
| Ask (`.pending`) | `prompt.title` "Recording Zoom meeting" (Call/Meeting/Huddle by app kind; Slack → huddle), `prompt.countdown` ring + seconds, `prompt.never`, `prompt.discard`, `prompt.keep` | Buttons answer and close. Clicking the body does nothing. No answer: kept after 5 s (+1 s grace) and panel closes. |
| Passive (Auto mode) | title, red dot | Fades after 3 s; no buttons. |
| Detected (Manual mode) | `prompt.dismiss` Not Now, `prompt.record` Record | Record starts recording; Not Now hides it for that call (the menu still offers `menu.recordDetected`). |

Check each variant with `--simulate-call` in that mode. A recording the user
kept or started is never trashed for being shorter than the minimum length;
an unanswered one is (log `session ended: tooShort (trashed)`). Never for This
App adds the app to `deniedApps` (Settings › Apps › Never recorded, Allow Again).

## 3. Library window (`menu.openLibrary`)

| Control | Identifier | Expected |
|---|---|---|
| Sidebar list | `library.list`, rows `library.row.<uuid>` | Newest first: app icon (FaceTime icon for avconferenced, phone glyph if not installed), title (rename > summary title > "<App> call"), date · duration, orange warning triangle, processing icon (red exclamation circle = failed). |
| Empty state | `library.empty`, `library.loadError` | "No Recordings" when the folder has no sessions. Unreadable folder (e.g. `chmod 000`) → `library.loadError`, "Can't Read the Library" with the system's reason. |
| Search | sidebar search field (AXSearchField "Search") | Filters by title and app name; no match → system "No Results". |
| Row context menu | `session.reveal`, `session.rename`, `session.retranscribe`, `session.summarize`, `session.runHook` (disabled without a hook), `session.trash` | Same as toolbar actions below. On the session being recorded, Transcribe/Summarize/Run Hook Again and Move to Trash (also `toolbar.trash`) are disabled. |
| Toolbar | `toolbar.reveal`, `toolbar.more` (menu with all actions), `toolbar.trash` | Reveal selects the folder in Finder. Transcribe/Summarize/Run Hook Again call `queue.retry(id, from:)`. A hook that exits non-zero adds "The hook exited with code N." to the detail's warnings. |
| Trash confirm | `library.trash.confirm` | Dialog explains the folder goes to the Trash; confirm → row disappears, folder is in ~/.Trash. Cancel keeps it. |
| Rename sheet | `rename.field`, `rename.save`, `rename.cancel` | Saves `userTitle`; empty restores the automatic title; saving the prefilled automatic title unchanged writes nothing. Return saves, Esc cancels. |
| Detail | `library.detail`, `detail.title`, `detail.inputDevice` | Header with app, long date, duration, "Microphone: <device>" when the manifest names it, processing badge, warnings (orange triangles; health flags in words, e.g. "The microphone could not be recorded…", and "…track was not compressed: <reason>" from `compressionError`). No selection → "No Recording Selected". |
| Player | `player.playPause` (Space), `player.scrubber`, `player.mute.remote/mic`, `player.solo.remote/mic` | Both tracks play in sync; scrubbing seeks both and keeps playing or paused as it was; solo wins over mute; speaker icon shows audibility. No files → controls disabled, "No audio files in this session folder." |
| Summary | `detail.summary` | Title, key points, action items with checkboxes (VoiceOver reads "To do: …" / "Done: …"). |
| Transcript | `detail.transcript`, lines `transcript.line.<n>` | "Them" in accent colour, "Me" secondary. Click a line → seeks there and plays; the current line is highlighted while playing. Unavailable shows its reason; not yet transcribed says "No transcript yet." or the queue step. |
| Failed transcript | `detail.transcriptFailed`, `detail.retranscribe` | Red "Transcription failed: <reason>" and a Transcribe Again button (same as `session.retranscribe`). |

## 4. Settings (⌘, or `menu.settings`)

Toolbar tabs with SF Symbols: General, Permissions, Apps, Browsers,
Transcription, Summary, Hook, Updates, Advanced (no ids; pick them by title,
`axdrive tab <title>`). Window 640 pt wide (680 pt tall with the toolbar),
grouped forms. Every change is saved at once: read it back with
`defaults export io.github.tinkpa.calltap -` and check it survives a relaunch.

**General** — `general.startMode` (Record and ask / Record automatically / Only
show a prompt; explanation updates), `general.minKeep` stepper 5–300 s,
`general.libraryPath`, `general.revealLibrary`, `general.chooseLibrary`
(folder panel). A new folder applies at once: the Library window shows its
sessions and the log says `library is now <folder>`. While a call is being
recorded, `general.switchNotice` ("CallTap switches to this folder when the
call being recorded ends.") shows until it ends.
`general.launchAtLogin` switch reflecting the *real* SMAppService status,
`general.launchAtLogin.status`, `general.openLoginItems` when approval is needed.
Outside /Applications the switch is disabled with "Move CallTap to the
Applications folder…"; an ad-hoc build in ~/Applications reads "Not
available" (`SMAppService` reports not found).

**Permissions** (`settings.permissions`) — rows `permission.<id>` grouped as
Required / Recommended / Only for features you turn on. Each row: icon, name,
reason, optional detail, badge `permission.<id>.status`, buttons
`permission.<id>.<request|openSettings|runTest|download|openApp>`.
Ids: `microphone`, `systemAudio`, `notifications`, `launchAtLogin`,
`speechModel`, `speechRecognition`, `appleIntelligence`,
`automation.<bundleID>` (installed browsers), `accessibility`.
Badges show what the system reports on this Mac right now (compare with the
`permissions:` log lines). Check: badge words are exactly Allowed ✓ (green) / Not allowed ✕ (red) / Not
asked yet / Needs check (orange) / Unknown — Run Test; Open System Settings
opens the exact pane; toggling a permission in System Settings shows up within
2 s and on returning to the app. System Audio shows what macOS reports
(`TCCAccessPreflight`: allowed, not allowed, or not asked yet with Allow…);
only when macOS does not say does it fall back to the last test, and without
one it says "Unknown — Run Test" (never "Allowed"). Run Test shows
"Testing…" then the result line "Last test passed/heard only silence/could
not run".

Pane names to expect (title of the System Settings window; check it, then
quit System Settings): Microphone, Screen & System Audio Recording,
Notifications, Speech Recognition, Automation, Login Items & Extensions;
Accessibility opens "Device Control and Data Access" (its macOS 27 name);
Apple Intelligence opens "Apple Intelligence & Siri" (or "Siri" where that is
the pane's name).

Do not press, in an automated pass, any control that makes macOS show a
permission prompt: `permission.microphone.request`, `.notifications.request`,
`.systemAudio.request` / `.runTest`, `.speechRecognition.request`,
`.automation.<id>.request`, `.accessibility.request`,
`advanced.checkPermissions` (it runs the System Audio test), their onboarding
twins, and `permission.speechModel.download` (downloads a model). Their
wiring is covered by `PermissionCenterTests.everyActionButtonReachesTheSystem`;
the owner checks the prompts by hand.

**Apps** — `apps.toggle.<id>` per catalog app (off = never recorded),
`apps.add` (choose a .app; it appears under "Added by you"; an app already in
the list is switched back on instead of added twice), `apps.remove.<id>`
(also drops its "Never recorded" entry), "Never recorded" section with
`apps.allow.<id>`.

**Browsers** — `browsers.appleEvents`, `browsers.accessibility` toggles; per
installed browser an Automation row (Allow… asks macOS once; "Open Chrome" when
not running; Firefox "Not scriptable"); Accessibility row (denied + Allow… when
the toggle is on and CallTap is not trusted). With Read tab addresses on, a
browser call that has not been answered yet makes macOS ask "CallTap wants to
control <browser>" once (from `automationConsentNeeded`); the row then shows
the answer.

**Transcription** — `transcription.enabled`, `transcription.language` (macOS 26
supported locales, else a short list), model row `permission.speechModel`
(Installed / Not downloaded + Download / Downloading… with a determinate bar
`permission.speechModel.progress` showing whole percent, "Preparing…" until
the size is known / Not available with reason; a failed download says
"Download failed: …" and offers Download again). Nothing downloads until
Download is clicked; the download continues if the window is closed.

**Summary** — `summary.enabled`; Apple Intelligence row with the real reason.

**Hook** — `hook.path`, `hook.choose`, `hook.remove`, `hook.reveal`,
`hook.testRun` (disabled without a script; runs it on a sample session in a
temp folder), `hook.result` (exit code + duration, stderr tail); the contract
(working folder, stdin, environment names, 2 min limit).

**Updates** — `updates.version`, `updates.automatic` (also stored in settings;
starts Sparkle), last checked, `updates.checkNow`. No network until one of these
is used.

**Advanced** — `advanced.startConfirm`, `advanced.browserStartConfirm`,
`advanced.idleLimit`, `advanced.soundDB`, `advanced.noRemoteSeconds`,
`advanced.remoteGoneSeconds`, `advanced.restoreDefaults` (disabled at
defaults).
Import: `advanced.importLegacy` "Import Recordings from the Prototype…" →
folder panel → sheet (below).
Troubleshooting: `advanced.checkPermissions` (switches to Permissions and runs
the System Audio test); `advanced.exportDiagnostics` (save panel,
`calltap-diagnostics-<time>.zip`; spinner `advanced.exportDiagnostics.progress`
and the button disabled while writing; then Finder shows the zip. It holds
`sessions/<folder>/session.json` + `files.txt`, `process-log.txt`,
`system.txt`, `extra/settings.json` (paths with ~), `extra/permissions.json`,
`extra/queue.json` if present; never audio, transcripts or summaries);
`advanced.saveTrace` (save panel, `calltap-trace-<time>.jsonl`, one line per
detection snapshot; Finder shows it; `calltap detect --replay` reads it);
`advanced.resetOnboarding` (opens the welcome window again; detection is not touched). Errors show an
alert "Something Went Wrong" with the reason.

**Import sheet** (460 pt wide). Choosing a folder only counts; nothing is
written until Import.

| State | Identifiers | Expected |
|---|---|---|
| Preview | `legacyImport.headline` ("128 recordings to import" / "1 recording to import"), `legacyImport.folder`, `legacyImport.details` (one container for all lines: "3 already imported."), `legacyImport.useAsLibrary` (only when the folder is not the library in use; on by default), `legacyImport.cancel`, `legacyImport.import` | Counts folders named `<app>-yyyy-MM-ddTHH-mm-ssZ` holding remote/mic audio and no `session.json`. Esc cancels. |
| Nothing to import | same | Headline "No new prototype recordings in this folder", explanation of the expected layout, Import disabled. |
| Importing | `legacyImport.progress`, `legacyImport.stop` | Bar; Stop cancels (already written manifests stay; importing again skips them). |
| Finished | `legacyImport.headline` ("Imported 12 recordings"), details (before / skipped counts), `legacyImport.done` | Each folder now has `session.json`; audio untouched. If the folder is the library, the sessions appear in the Library. |
| Finished, folder switched | `legacyImport.done` | When "Use this folder for recordings" was on and something was imported: Settings › General shows the new folder and the Library shows its sessions ("The Library now shows this folder."; while recording "…when the call being recorded ends."). |
| Failed | `legacyImport.done` | Red icon and the reason. |

## 5. Onboarding (first launch, or Advanced › Show Welcome Again)

Window 600 pt wide (about 590 pt tall), hidden title bar. Footer: page dots, `onboarding.back`,
`onboarding.continue` (Return), `onboarding.finish` Done on the last page.
Each page's container is `onboarding.<page>`.

| Page | Identifier | Check |
|---|---|---|
| Welcome | `onboarding.welcome` | Three feature lines. |
| Consent | `onboarding.consent` | `onboarding.consentLink` opens the bundled consent notes in a sheet (`consent.sheet`, close with `consent.done`); Continue disabled until `onboarding.consentToggle` is checked. |
| Microphone | `onboarding.microphone` | Card with badge and Allow… (`onboarding.microphone.request`) → system prompt; badge turns Allowed. |
| System Audio | `onboarding.systemAudio` | `onboarding.systemAudio.runTest` → "Testing…", macOS may prompt; result `onboarding.systemAudio.result`: green "Test passed", red "Test failed: only silence" with `onboarding.systemAudio.openSettings`, or orange "could not run" + message. |
| Notifications | `onboarding.notifications` | Allow… → system prompt. |
| Library | `onboarding.library` | `onboarding.chooseFolder`, `onboarding.libraryPath`. |
| Transcription | `onboarding.transcription` | `onboarding.language`; model card `onboarding.speechModel.status` with Download (`onboarding.speechModel.download`), then the determinate bar `onboarding.speechModel.progress`. |
| Done | `onboarding.done` | Title "You're all set", or "Almost done" with an orange icon while a required permission is missing. Required permissions `onboarding.summary.<id>` with badges, orange note if any is missing, `onboarding.automaticUpdates` toggle (opt-in for Sparkle). `onboarding.finish` closes it and, on the first run, starts detection; it never shows again on launch. |

## 6. Other behaviour

- One-time alert "The other side is recording as silence" when the controller
  sets `showSystemAudioAlert`; Open System Settings goes to the Audio Capture pane.
- "Transcript ready" / "Summary ready" notification when processing finishes
  (only if notifications are allowed); clicking it opens the Library.
- Light and dark: switch in System Settings › Appearance; everything uses
  system colours.

# CallTap app — UI test script

Every control on every screen, what it should do, and how to check it.
Identifiers are `accessibilityIdentifier`s (usable from XCUITest, the
Accessibility Inspector or computer-use tools).

## Setup

```sh
Packaging/build-app.sh --debug
open build/CallTap.app                        # normal launch
open build/CallTap.app --args --demo-prompt ask   # also: passive, detected
build/CallTap.app/Contents/MacOS/CallTap --snapshot /tmp/calltap-snap
```

- `--snapshot <dir>` renders every screen and permission state (light/dark,
  en/zh-Hans) to `<dir>/<lang>/*.png`, and 2×2 contact sheets to `<dir>/sheets/`.
  It never touches settings, the library or permissions.
- `--demo-prompt <variant>` shows the prompt panel with a sample Zoom call;
  its buttons only close it. Use it to check the panel's real look (Liquid Glass
  on macOS 26+, material before).
- Chinese UI: `open build/CallTap.app --args -AppleLanguages "(zh-Hans)"`.
- Fresh first run: `defaults delete io.github.tinkpa.calltap` (removes only
  CallTap's own preferences).
- While Recording/Detection modules are stubs, the controller stays idle:
  status shows "Detection paused"/"Listening", Record… lists nothing.

## 1. Menu bar extra

Icon: `waveform.circle` (listening), `pause.circle` (paused), `phone.circle.fill`
(manual: call detected), red `record.circle.fill` while recording or asking.
Click it; a window-style menu (300 pt) opens.

| Control | Identifier | Expected |
|---|---|---|
| Detection switch | `menu.detectionToggle` | Off → status "Detection paused", icon pause; on → "Listening for calls". |
| Status block | `menu.status` | Title + subtitle by mode; while recording: "Recording Zoom · 12:04" timer ticking each second, two meters `menu.meter.remote` (Them) / `menu.meter.mic` (Me). |
| Keep / Don't Record / Never for This App | `menu.keep`, `menu.discard`, `menu.never` | Only in Ask-mode pending state; call `keep()` / `discard()` / `neverForApp()`. Never adds the app to Settings › Apps › Never recorded. |
| Record (detected) | `menu.recordDetected` | Manual mode only; starts recording the detected app. |
| Permission warning rows | `menu.permissionWarning.<id>` | One per missing required permission (microphone, systemAudio). Click → menu closes, Settings opens on Permissions. |
| Health warning | `menu.healthWarning` | Shown when the remote track looks like a denied System Audio permission; click → Settings › Permissions. |
| Last error | `menu.lastError` | Text of `SessionController.lastError`. |
| Record… | `menu.record` | Expands inline (chevron rotates) to `menu.record.<catalogID>` rows, or `menu.record.empty` "No call app is using audio right now." Disabled while finishing. |
| Stop Recording | `menu.stop` | Replaces Record… while recording; stops. |
| Recent rows | `menu.recent.<uuid>` | Last 5 sessions: icon, title, "Dec 2, 8:16 AM · 44m", warning triangle (tooltip lists warnings), processing icon (spinner while working). Click → Library opens with it selected. |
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
| Detected (Manual mode) | `prompt.dismiss` Not Now, `prompt.record` Record | Record starts recording; Not Now hides it for that call. |

## 3. Library window (`menu.openLibrary`)

| Control | Identifier | Expected |
|---|---|---|
| Sidebar list | `library.list`, rows `library.row.<uuid>` | Newest first: app icon (FaceTime icon for avconferenced, phone glyph if not installed), title (rename > summary title > "<App> call"), date · duration, warning icon, processing icon. |
| Empty state | `library.empty` | "No Recordings" when the folder has no sessions. Unreadable folder → "Can't Read the Library". |
| Search | sidebar search field | Filters by title and app name; no match → system "No Results". |
| Row context menu | `session.reveal`, `session.rename`, `session.retranscribe`, `session.summarize`, `session.runHook` (disabled without a hook), `session.trash` | Same as toolbar actions below. |
| Toolbar | `toolbar.reveal`, `toolbar.more` (menu with all actions), `toolbar.trash` | Reveal selects the folder in Finder. Transcribe/Summarize/Run Hook Again call `queue.retry(id, from:)`. |
| Trash confirm | `library.trash.confirm` | Dialog explains the folder goes to the Trash; confirm → row disappears, folder is in ~/.Trash. Cancel keeps it. |
| Rename sheet | `rename.field`, `rename.save`, `rename.cancel` | Saves `userTitle`; empty restores the automatic title. Return saves, Esc cancels. |
| Detail | `library.detail`, `detail.title` | Header with app, long date, duration, processing badge, warnings. |
| Player | `player.playPause` (Space), `player.scrubber`, `player.mute.remote/mic`, `player.solo.remote/mic` | Both tracks play in sync; scrubbing seeks both; solo wins over mute; speaker icon shows audibility. No files → controls disabled, "No audio files in this session folder." |
| Summary | `detail.summary` | Title, key points, action items with checkboxes. |
| Transcript | `detail.transcript`, lines `transcript.line.<n>` | "Them" in accent colour, "Me" secondary. Click a line → seeks there and plays; the current line is highlighted while playing. Failed/unavailable states show their message. |

## 4. Settings (⌘, or `menu.settings`)

Toolbar tabs with SF Symbols: General, Permissions, Apps, Browsers,
Transcription, Summary, Hook, Updates, Advanced. Window 640×600, grouped forms.

**General** — `general.startMode` (Record and ask / Record automatically / Only
show a prompt; explanation updates), `general.minKeep` stepper 5–300 s,
`general.libraryPath`, `general.revealLibrary`, `general.chooseLibrary`
(folder panel; on change the pipeline is rebuilt when no call is recording),
`general.launchAtLogin` switch reflecting the *real* SMAppService status,
`general.launchAtLogin.status`, `general.openLoginItems` when approval is needed.
Outside /Applications the switch is disabled with "Move CallTap to the
Applications folder…".

**Permissions** (`settings.permissions`) — rows `permission.<id>` grouped as
Required / Recommended / Only for features you turn on. Each row: icon, name,
reason, optional detail, badge `permission.<id>.status`, buttons
`permission.<id>.<request|openSettings|runTest|download|openApp>`.
Ids: `microphone`, `systemAudio`, `notifications`, `launchAtLogin`,
`speechModel`, `speechRecognition`, `appleIntelligence`,
`automation.<bundleID>` (installed browsers), `accessibility`.
Check: badge words are exactly Allowed ✓ (green) / Not allowed ✕ (red) / Not
asked yet / Needs check (orange) / Unknown — Run Test; Open System Settings
opens the exact pane; toggling a permission in System Settings shows up within
2 s and on returning to the app. System Audio without a test says
"Unknown — Run Test" (never "Allowed"). Run Test shows "Testing…" then the
result line "Last test passed/heard only silence/could not run".

**Apps** — `apps.toggle.<id>` per catalog app (off = never recorded),
`apps.add` (choose a .app; it appears under "Added by you"), `apps.remove.<id>`,
"Never recorded" section with `apps.allow.<id>`.

**Browsers** — `browsers.appleEvents`, `browsers.accessibility` toggles; per
installed browser an Automation row (Allow… asks macOS once; "Open Chrome" when
not running; Firefox "Not scriptable"); Accessibility row (denied + Allow… when
the toggle is on and CallTap is not trusted).

**Transcription** — `transcription.enabled`, `transcription.language` (macOS 26
supported locales, else a short list), model row `permission.speechModel`
(Installed / Not downloaded + Download / Downloading spinner / Not available
with reason). Nothing downloads until Download is clicked.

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
defaults), `advanced.checkPermissions` (switches to Permissions and runs the
System Audio test), `advanced.exportDiagnostics` (save panel → JSON with
settings, paths abbreviated with ~, permission states, manifests; no audio or
text), `advanced.resetOnboarding` (opens the welcome window again).

## 5. Onboarding (first launch, or Advanced › Show Welcome Again)

Window 600×560, hidden title bar. Footer: page dots, `onboarding.back`,
`onboarding.continue` (Return), `onboarding.done` on the last page.

| Page | Identifier | Check |
|---|---|---|
| Welcome | `onboarding.welcome` | Three feature lines. |
| Consent | `onboarding.consent` | `onboarding.consentLink` opens docs/CONSENT.md on GitHub; Continue disabled until `onboarding.consentToggle` is checked. |
| Microphone | `onboarding.microphone` | Card with badge and Allow… (`onboarding.microphone.request`) → system prompt; badge turns Allowed. |
| System Audio | `onboarding.systemAudio` | `onboarding.systemAudio.runTest` → "Testing…", macOS may prompt; result `onboarding.systemAudio.result`: green "Test passed", red "Test failed: only silence" with `onboarding.systemAudio.openSettings`, or orange "could not run" + message. |
| Notifications | `onboarding.notifications` | Allow… → system prompt. |
| Library | `onboarding.library` | `onboarding.chooseFolder`, `onboarding.libraryPath`. |
| Transcription | `onboarding.transcription` | `onboarding.language`; model card with Download (`onboarding.speechModel.download`) and spinner. |
| Done | `onboarding.done` | Required permissions with badges, orange note if any is missing, `onboarding.automaticUpdates` toggle (opt-in for Sparkle). Done closes and never shows again on launch. |

## 6. Other behaviour

- One-time alert "The other side is recording as silence" when the controller
  sets `showSystemAudioAlert`; Open System Settings goes to the Audio Capture pane.
- "Transcript ready" / "Summary ready" notification when processing finishes
  (only if notifications are allowed); clicking it opens the Library.
- Light and dark: switch in System Settings › Appearance; everything uses
  system colours.

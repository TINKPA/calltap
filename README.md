# CallTap

[简体中文](README.zh-Hans.md)

CallTap is a macOS menu bar app that notices when you are on a call and
records it as two aligned tracks: the other side, taken from the calling
app's own audio output, and your side, from the microphone. After the call it
transcribes both tracks on your Mac, labels them **Me** and **Them**, and
writes a short summary with Apple's on-device model. Nothing leaves your Mac.

It works with FaceTime (including iPhone calls relayed to the Mac), Zoom,
Teams, WeChat, WhatsApp, Slack huddles, meetings in Chrome, Edge, Arc, Brave
and Safari, and any app you add yourself. FaceTime and Zoom are verified on
real calls; the other catalog entries are marked unverified until someone
confirms them (`calltap catalog` lists which).

Free and open source under the [MIT License](LICENSE). This project is not
related to other repositories that use the name "calltap".

## Screenshots

Sample data only (made-up calls with synthetic voices).

| | English | 简体中文 |
|---|---|---|
| Menu bar, while recording | <img src="docs/screenshots/menu-en.png" width="300" alt="Menu bar extra while recording"> | <img src="docs/screenshots/menu-zh-Hans.png" width="300" alt="菜单栏，录音中"> |
| Ask panel (Record and ask) | <img src="docs/screenshots/prompt-ask-en.png" width="388" alt="Ask panel with Keep, Don't Record and Never for This App"> | <img src="docs/screenshots/prompt-ask-zh-Hans.png" width="388" alt="询问面板"> |
| Library: player, summary, transcript | <img src="docs/screenshots/library-en.png" width="400" alt="Library window with a summarized session"> | <img src="docs/screenshots/library-zh-Hans.png" width="400" alt="资料库窗口"> |
| Settings › Permissions | <img src="docs/screenshots/settings-permissions-en.png" width="320" alt="Settings, Permissions tab"> | <img src="docs/screenshots/settings-permissions-zh-Hans.png" width="320" alt="设置 › 权限"> |
| Welcome | <img src="docs/screenshots/onboarding-en.png" width="300" alt="Welcome window, first page"> | <img src="docs/screenshots/onboarding-zh-Hans.png" width="300" alt="欢迎窗口"> |

The permission badges show what macOS reported on the test Mac (an
unsigned build, so nothing had been asked yet).

## Requirements

| Feature | macOS |
|---|---|
| Recording | 14.4 or later |
| Transcription (on-device `SpeechAnalyzer`) | 26 or later; on 14.4–15 only languages whose dictation model you installed |
| Summaries (Apple Foundation Models) | 26 or later, with Apple Intelligence turned on |

Older systems still record; the features they lack show "needs macOS 26" in
Settings.

## Install

**Disk image.** Download `CallTap-<version>.dmg` from
[Releases](https://github.com/tinkpa/calltap/releases), open it and drag
CallTap into Applications. Open it from Applications, not from the disk image
or Downloads.

**Homebrew.**

```sh
brew install --cask tinkpa/tap/calltap
```

CallTap is not in the official Homebrew cask repository, which only takes
notarized apps; the fully qualified name above adds and trusts our tap.

### First launch: Open Anyway

CallTap is signed with the project's own certificate but is not notarized by
Apple (that needs a paid developer account), so macOS blocks the first launch.
**On macOS 15 and later, right-click › Open no longer gets past this.** Do this
once:

1. Open CallTap from Applications. macOS says it cannot verify the app. Click
   **Done** (not Move to Trash).
2. Open **System Settings › Privacy & Security** and scroll to the Security
   section. Click **Open Anyway** next to the CallTap message. The button is
   there for about an hour after step 1.
3. Enter your password, then click **Open**.

Updates, from inside the app or with `brew upgrade`, are signed with the same
certificate, so they open without this step and keep your permissions.
[docs/INSTALL.md](docs/INSTALL.md) has the details and a Terminal alternative.

## Permissions

Setup asks for Microphone, System Audio Recording and Notifications. The
optional ones are asked for only when the feature that needs them runs or is
turned on. Settings › Permissions shows the state of each one.

| Permission | Why | Where to change it |
|---|---|---|
| Microphone | Records your side of the call | Privacy & Security › Microphone |
| System Audio Recording | Records the other side from the call app's output (a Core Audio process tap) | Privacy & Security › Screen & System Audio Recording |
| Notifications (optional) | Tells you when a transcript or summary is ready | Notifications |
| Speech Recognition | Only asked if macOS requires it for on-device transcription | Privacy & Security › Speech Recognition |
| Automation (per browser, optional) | Reads tab addresses to tell a meeting from a video; asked the first time a browser looks like a meeting (Settings › Browsers › Read tab addresses) | Privacy & Security › Automation |
| Accessibility (optional) | Settings › Browsers › Better browser detection (off by default): reads window titles, also for Firefox | Privacy & Security › Accessibility |

macOS gives no way to read the System Audio Recording permission. If it is
off, the other side records as silence; CallTap notices a remote track that
stays exactly silent while the app is playing audio, warns you once, and keeps
that recording.

## How it works

**Detection.** CallTap watches which processes use the microphone and which
play audio, about once a second. A recording starts when some app other than
CallTap uses the mic and an app from the call catalog is in a call for 1.5
seconds:

- Call and meeting apps (FaceTime, Zoom, Teams…) count as soon as they use the
  mic, because a muted meeting may play nothing.
- Chat apps with voice messages or dictation (WeChat, WhatsApp, Telegram,
  Feishu/Lark, DingTalk) count only when they also play audio, so a voice
  message does not start a recording.
- Browsers count when their own audio processes use the mic and play audio
  for 3 seconds, or sooner when the browser reports a live WebRTC connection.
- Apps not in the catalog never start a recording. Add your own in Settings ›
  Apps.

The recording stops 6 seconds after the app stops using the mic and playing
audio. Recordings shorter than 20 seconds go to the Trash (Settings › General ›
Keep recordings longer than).

**Start modes** (Settings › General › When a call starts). *Record and ask*
(default): recording starts at once, so the first words are kept, and a small
panel offers **Keep**, **Don't Record** or **Never for This App**; no answer in
5 seconds keeps it. *Record automatically* records without asking. *Only show
a prompt* records nothing until you click **Record** in the panel or the menu.

**After the call.** Each call gets a folder in your library (default
`~/Documents/CallTap`, changeable in Settings):

```
2026-12-03 1403 Zoom/
├── remote.m4a      the other side
├── mic.m4a         you
├── session.json    times, devices, detection details, step results
├── transcript.md   Me / Them, interleaved by time
├── transcript.json the same, with exact times (used by the Library)
└── summary.md      title, key points, action items
```

Audio is written as CAF while recording (safe if the Mac crashes) and turned
into AAC once the call is over. Transcription and the summary run in the
background and pause while another call is being recorded. Old files are
moved to the Trash, never deleted.

**Post-session hook.** Settings › Hook can run one script of yours after each
session, to file transcripts elsewhere or notify another tool. It runs in the
session folder with `session.json` on stdin and `CALLTAP_SESSION_DIR`,
`CALLTAP_SESSION_ID` and `CALLTAP_EVENT=session.finished` in its environment.

**Command-line helper.** The app bundle contains a debugging tool:

```sh
/Applications/CallTap.app/Contents/Helpers/calltap list      # processes using audio right now
/Applications/CallTap.app/Contents/Helpers/calltap catalog   # the built-in call app catalog
```

## Known limits

- **A browser is recorded as a whole.** Tapping a browser records every tab
  that plays sound, not only the meeting tab. Pause other tabs during a call.
- **Firefox** detection and recording are untested.
- **Transcription needs macOS 26** for most languages. On macOS 14.4–15 it
  works only for languages whose on-device dictation model is installed
  (usually English). There is no automatic language detection: pick the
  language in Settings › Transcription, then use **Transcribe Again** in the
  Library for recordings made before the change.
- **One speaker label per side.** Several people on the remote side are all
  "Them".
- **Consent is your responsibility.** Recording laws differ by country and
  state; some require everyone on the call to agree. Read
  [docs/CONSENT.md](docs/CONSENT.md). CallTap does not announce itself to the
  other side.

## Privacy

No accounts, no analytics, no cloud. The only network traffic is the update
check, which you opt into, and the download of Apple's speech model, which
macOS makes when you click Download. See
[docs/PRIVACY.md](docs/PRIVACY.md).

## Build from source

```sh
git clone https://github.com/tinkpa/calltap.git && cd calltap
swift test
Packaging/build-app.sh --dev --install    # ~/Applications/CallTap Dev.app, ad-hoc signed
```

An ad-hoc signed build gets a new identity on every build, so macOS asks for
permissions again each time; [docs/SIGNING.md](docs/SIGNING.md) shows how to
sign dev builds with a local certificate instead.
[CONTRIBUTING.md](docs/CONTRIBUTING.md) covers the code layout and how to
report a detection problem.

## Documentation

- [Install and troubleshooting](docs/INSTALL.md)
- [Privacy](docs/PRIVACY.md)
- [Recording consent](docs/CONSENT.md)
- [Signing and releases](docs/SIGNING.md)
- [Contributing](docs/CONTRIBUTING.md)
- [Third-party software](docs/THIRD_PARTY.md)
- [Architecture](docs/ARCHITECTURE.md)

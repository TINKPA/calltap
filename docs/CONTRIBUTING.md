# Contributing

Thanks for helping. Bug reports with a clear "what happened, what I
expected, which call app" are as welcome as code.

## Set up

You need macOS 14.4 or later and Xcode 26 or later (Swift 6).

```sh
swift build
swift test
Packaging/build-app.sh --dev --install     # ~/Applications/CallTap Dev.app
```

`--dev` gives the build its own bundle ID (`io.github.tinkpa.calltap.dev`) so
it never mixes permissions with an installed release. Ad-hoc signed builds get
a new identity each time, so macOS asks for Microphone and System Audio
Recording again after every rebuild; sign with a local development
certificate to avoid that ([SIGNING.md](SIGNING.md#development-builds)).

Other build options: `Packaging/build-app.sh --help`. A disk image of the
current build: `Packaging/make-dmg.sh`.

## Code layout

All logic is in the Swift package so `swift test` covers it without a GUI;
the app target is a thin SwiftUI layer on top. See
[ARCHITECTURE.md](ARCHITECTURE.md) §4–§5 for the modules and their contracts.

```
Sources/CallTapCore     shared types
Sources/AudioCapture    process tap + microphone recorders, aligned CAF writer
Sources/Detection       audio process monitor, pure call detector, app catalog
Sources/Recording       session controller and post-processing queue
Sources/Library         session folders, manifest, compression, legacy import
Sources/Transcription   on-device speech engines, Me/Them merger
Sources/Summary         Foundation Models summaries
Sources/Hooks           post-session hook runner
Sources/calltap-cli     the `calltap` debugging helper
App/                    menu bar app, Settings, Library window, onboarding
Packaging/              build, DMG, appcast, Homebrew cask, release identity
```

## Rules

- Swift 6 language mode with strict concurrency; no warnings. Public types are
  `Sendable`.
- Audio IO callbacks never allocate, lock, log or touch files: they copy
  samples into a ring buffer and return.
- Public Apple APIs only. No private frameworks or private TCC calls.
- Never delete user files: move them to the Trash (`FileManager.trashItem`).
- Do not copy code from GPL, AGPL or unlicensed projects. Ideas and snippets
  from permissively licensed projects are credited in
  [THIRD_PARTY.md](THIRD_PARTY.md).
- Tests use swift-testing (`import Testing`). Tests that need real audio
  devices skip themselves when the `CI` environment variable is set.
- No personal names, e-mail addresses or home-folder paths in code, tests or
  docs; write `~` or a placeholder.

## Adding a call app

Apps live in `Sources/Detection/Resources/catalog.json`, not in code. An
entry gives the app's bundle IDs, its kind (app, meeting, chat, browser), the
tap target rule, and `micAloneStarts`: `true` for call and meeting apps,
`false` for chat apps whose voice messages or dictation also use the mic.
New entries start with `"verified": false`; set it to `true` in a separate
change once a real call confirmed detection and recording.

## Reporting a detection problem

Include:

1. macOS version, CallTap version, the call app and its version.
2. What happened (no recording, recording that should not have started,
   recording that stopped early).
3. The output of this command, run while the problem happens:

   ```sh
   /Applications/CallTap.app/Contents/Helpers/calltap list
   ```

4. For a browser meeting, also `calltap assertions`.

Never attach recordings of other people without their consent.

## Pull requests

- One topic per pull request; describe the user-visible change.
- `swift build` and `swift test` pass; CI runs both plus an app build.
- Update the docs that the change affects.
- Behaviour that came from a real incident (a missed or false recording) gets
  a regression fixture under `Tests/DetectionTests/Fixtures/`.

## Releases

Maintainers release by pushing a `v<x.y.z>` tag; see
[SIGNING.md](SIGNING.md#5-releasing).

# App

The SwiftUI menu bar app on top of the `Recording` product (docs/ARCHITECTURE.md §6.3, §8).

- `Model/` — `AppModel` (composition root around `SessionController.live()`),
  `LegacyImportPreview` (counts prototype recordings before
  `SessionController.importLegacy(from:)` runs), `LibraryModel`, `TwoTrackPlayer`,
  `UpdaterModel` (Sparkle), `Notifier`.
- `Permissions/` — `PermissionCenter` and the pure `PermissionMapper`; every
  permission CallTap depends on, with its real state and the action that fixes it.
- `Presentation/` — pure value logic (processing state, titles, transcript and
  summary parsing), unit-tested.
- `Views/` — presentational views take plain values and closures; `*Container`
  views bind them to the models.
- `Support/` — `Troubleshooting` (diagnostics zip via `Library.Diagnostics`,
  detection trace), localization, System Settings links.
- `Snapshot/` — `--snapshot <dir>` renders every screen with sample data.
- `Info.plist` + `InfoPlist/<lang>.lproj/InfoPlist.strings` — bundle keys and
  the localized permission prompts; `Packaging/build-app.sh` copies both.

Strings go through `L("…")` into `Resources/<lang>.lproj/Localizable.strings`
(English keys); `L10nCoverageTests` fails when a key is missing or unused.
How to click through everything: `UITEST.md`.

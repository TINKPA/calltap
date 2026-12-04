# App

The SwiftUI menu bar app on top of the `Recording` product (docs/ARCHITECTURE.md §6.3, §8).

- `Model/` — `AppModel` (composition root), `AppServices` (store + queue +
  controller for one library folder), `LibraryModel`, `TwoTrackPlayer`,
  `UpdaterModel` (Sparkle), `Notifier`.
- `Permissions/` — `PermissionCenter` and the pure `PermissionMapper`; every
  permission CallTap depends on, with its real state and the action that fixes it.
- `Presentation/` — pure value logic (processing state, titles, transcript and
  summary parsing), unit-tested.
- `Views/` — presentational views take plain values and closures; `*Container`
  views bind them to the models.
- `Snapshot/` — `--snapshot <dir>` renders every screen with sample data.

Strings go through `L("…")` into `Resources/<lang>.lproj/Localizable.strings`
(English keys); `L10nCoverageTests` fails when a key is missing or unused.
How to click through everything: `UITEST.md`.

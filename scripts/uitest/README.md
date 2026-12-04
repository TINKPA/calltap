# UI test tools

`axdrive` drives a running CallTap through the Accessibility API. It is how
the manual pass in [`App/UITEST.md`](../../App/UITEST.md) presses every
control, reads state back and takes window screenshots, without a mouse.

```sh
swiftc -O -o scripts/uitest/axdrive scripts/uitest/axdrive.swift
scripts/uitest/axdrive ids              # every identifier on screen
scripts/uitest/axdrive dupes            # exit 1 on a duplicate or leaked id
```

The binary is not checked in (`.gitignore`). The app that runs it (Terminal,
or the agent's shell) needs Accessibility and, for `shot`, Screen Recording.
Run the commands below with `./axdrive` from this folder or with the full path.

## Commands

The header of `axdrive.swift` lists every command. The ones a pass uses most:

| Command | Use |
|---|---|
| `menu` | Open or close the menu bar extra. It posts a real click at the status item: `MenuBarExtra(.window)` ignores AXPress. The menu bar must be visible (not a full-screen space). |
| `press <id> [title]` | AXPress a control by `accessibilityIdentifier`. |
| `tab <title>` | Pick a Settings tab (toolbar items have no ids). |
| `select <id>` / `showmenu <id>` / `pick <id or title>` | Select a Library row, open its context menu (right-click), choose an item. |
| `action <id> AXIncrement` | Step a slider (the scrubber seeks 5 s). AXValue on SwiftUI sliders is read-only. |
| `focus <id>`, `type <text>`, `key return` | Edit a text field. `type` sends US key codes so formatted fields (the stepper) accept them. |
| `wait <id> [s]`, `gone <id> [s]` | Synchronise with panels and sheets. |
| `get <id> [attr]` | Read a value back (AXValue by default). |
| `windows`, `tree [depth] [all]`, `ids` | See what is on screen; `all` includes disabled state and menus. |
| `dupes` | Check identifiers: no two controls share one, no container passes its id to its children, and list controls without an id. Run it on every screen. |
| `shot <prefix>` | Save each CallTap window as `<prefix>-<n>.png` (window only, no desktop). |
| `frame <id>`, `move <id> x y` | Read a window's frame, move a window. A glass panel captured alone has no backdrop: move a CallTap window under it and `screencapture -R` the panel's frame. |

Environment:

- `AXDRIVE_BUNDLE=com.apple.systempreferences axdrive frontmost` checks
  which pane an "Open System Settings" button reached.
- `AXDRIVE_HID=1 axdrive key 5 cmd,shift` posts system-wide instead of to
  CallTap, e.g. Go to Folder in an open panel (`5` is the raw key code of G).

`step.sh <name> [id…]` presses ids in order, then prints the tree and saves
screenshots, for a quick look at one step.

## Simulated call (debug builds only)

A debug build (`Packaging/build-app.sh --debug`) accepts

```sh
open -a CallTap --args --simulate-call us.zoom.xos 30 2   # bundle ID, seconds, delay
```

The detector and pipeline run for real; only the process list and the two
recorders are scripted (a quiet tone), so no audio is tapped and no
permission prompt can appear. Use it for the prompt panel and the menu's
Ask / Auto / Manual states. Release builds do not contain this code.

## Safety

- Use a temporary library (Settings › General › Choose…, or `libraryPath`
  in the settings), never a real one.
- Do not press controls that raise a system permission prompt (see
  `App/UITEST.md` › Permissions); check they are wired with the unit tests.
- Files go to the Trash (`mv … ~/.Trash/`), never `rm`.

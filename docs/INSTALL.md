# Installing CallTap

CallTap needs macOS 14.4 or later. Transcription and summaries need macOS 26
(see the [README](../README.md#requirements)).

## 1. Put the app in Applications first

Download `CallTap-<version>.dmg` from the
[Releases page](https://github.com/tinkpa/calltap/releases), open it and drag
**CallTap** onto **Applications**. Eject the disk image.

Always start CallTap from `/Applications` (or `~/Applications`):

- An app opened straight from the disk image or from Downloads runs from a
  hidden, read-only copy (macOS "app translocation"). Updates then fail
  without telling you.
- Do not keep the app in an iCloud-synced folder such as Desktop or Documents
  with iCloud Drive on. iCloud adds file attributes that break the code
  signature.

With Homebrew this is done for you:

```sh
brew install --cask tinkpa/tap/calltap
```

Use the fully qualified name: Homebrew 6 and later only run casks from
third-party taps that you name explicitly. The official homebrew/cask
repository does not accept apps that are not notarized, which is why CallTap
has its own tap.

## 2. Open Anyway (once)

CallTap is signed with the project's own certificate, not an Apple Developer
ID, and is not notarized. Gatekeeper therefore stops the first launch.
**Since macOS 15, Control-click › Open no longer offers a way past this.**

1. Double-click CallTap in Applications. An alert says Apple could not verify
   that CallTap is free of malware. Click **Done**. Do not click Move to Trash.
2. Open  › **System Settings** › **Privacy & Security**. Scroll down to
   **Security**. You will see "CallTap was blocked to protect your Mac" with an
   **Open Anyway** button. It stays for about an hour after step 1; if it is
   gone, repeat step 1.
3. Click **Open Anyway**, enter your login password, then
   click **Open** in the final dialog.

You do this once per installed copy. In-app updates (Sparkle) and
`brew upgrade --cask calltap` install builds signed with the same
certificate, so macOS keeps both the approval and the permissions you gave.

### Terminal alternative

If you prefer, remove the quarantine flag yourself instead of using Open
Anyway. Only do this for a copy you downloaded from the official Releases
page:

```sh
xattr -dr com.apple.quarantine /Applications/CallTap.app
```

You can check what you downloaded before opening it:

```sh
codesign -dv --verbose=2 /Applications/CallTap.app 2>&1 | grep Authority
# Authority=calltap Release
codesign -d -r- /Applications/CallTap.app
# must equal the designated requirement in docs/SIGNING.md
```

## 3. First run

CallTap appears in the menu bar (it has no Dock icon). The welcome window
walks through:

1. **Microphone**: for your side of the call.
2. **System Audio Recording**: for the other side. CallTap plays a short quiet
   tone to its own muted tap; the system prompt appears and the tone proves
   the permission works.
3. **Notifications**: used only when CallTap's own panel cannot be shown.
4. **Recording consent**: please read [CONSENT.md](CONSENT.md).
5. **Library folder**: where recordings go (default `~/Documents/CallTap`).
6. **Speech model**: on macOS 26 and later CallTap downloads Apple's speech
   model for your language through macOS (about 400 MB for English).
7. **Updates**: whether CallTap may check for updates. Off unless you turn it on.

Browser Automation and Accessibility are asked for later, only if you use
browser meetings and turn the option on.

## Updating

- **In the app:** Settings › Updates. Sparkle verifies each update's
  signature before installing it.
- **Homebrew:** `brew upgrade --cask calltap`.

## Uninstalling

Quit CallTap and move `/Applications/CallTap.app` to the Trash, or run
`brew uninstall --cask calltap`. `brew uninstall --zap --cask calltap` also
removes settings and caches. Neither touches your recordings in the library
folder.

To remove the permissions too:

```sh
tccutil reset Microphone io.github.tinkpa.calltap
tccutil reset AudioCapture io.github.tinkpa.calltap
tccutil reset SpeechRecognition io.github.tinkpa.calltap
```

## Troubleshooting

**The other side is silent.** System Audio Recording is probably off. Check
System Settings › Privacy & Security › Screen & System Audio Recording, then
CallTap Settings › Advanced › Check permissions. macOS does not tell apps
whether this permission is granted; a denied tap records exact silence.

**My side is silent.** Check the Microphone permission. If you use a
Bluetooth headset, CallTap records the built-in microphone unless the call app
already uses the headset microphone, so that it never switches your headset
into its low-quality call mode.

**A call was not detected.** Is the app in Settings › Apps? Run
`/Applications/CallTap.app/Contents/Helpers/calltap list` during the call and
include the output in a bug report.

**"CallTap is damaged and can't be opened".** The download is incomplete or
the app was copied through a folder that changed it (for example iCloud
Drive). Download the disk image again and copy the app straight into
Applications.

**Open Anyway is not shown.** Open CallTap once more from Applications, then
go back to Privacy & Security within the hour. Managed Macs may block apps
that are not notarized entirely; ask your administrator.

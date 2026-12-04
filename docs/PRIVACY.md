# Privacy

CallTap records, transcribes and summarizes calls entirely on your Mac.

## Network

CallTap makes no network connections except these two:

1. **Update check (opt-in).** Only if you turn on "Check for updates
   automatically" (last setup step, or Settings › Updates) or choose
   **Check for Updates…** in the menu, CallTap's updater (Sparkle) downloads
   the release feed from `tinkpa.github.io` and, when you accept an update,
   the new version from GitHub. It sends no identifiers beyond what any HTTPS
   request carries (the app and Sparkle versions in the User-Agent); Sparkle's
   system profiling stays off. Until then the updater is not even started.
2. **Apple's speech model download.** On macOS 26 and later, when you click
   **Download** for a language (in setup or Settings › Transcription), CallTap
   asks macOS to install Apple's on-device speech model for it
   (`AssetInventory`). macOS downloads that model from Apple, as it does for
   Dictation. No audio or text is sent. Transcription never starts a download
   by itself; without the model it reports that the model is missing.

Apple Intelligence downloads and updates its own model as part of macOS;
CallTap does not ask for that. The "Read about recording consent" link in
setup opens this project's web page in your browser.

There are **no analytics**, no crash reporting, no accounts and no cloud
services.

## What stays on your Mac

- Audio, transcripts, summaries and `session.json` are written only to the
  library folder you chose.
- Transcription uses Apple's on-device speech recognition.
- Summaries use Apple Foundation Models' on-device model only, never Apple's
  Private Cloud Compute.
- Settings are stored in CallTap's preferences and Application Support folder.

## Your own hook script

If you set a post-session hook in Settings › Hook, CallTap runs that script
after each session and gives it the session folder. What the script does with
the recording, including sending it anywhere, is up to you.

## Other people on the call

CallTap records other people's voices. See [CONSENT.md](CONSENT.md).

# Third-party software and credits

## Bundled with the app

### Sparkle 2

The in-app updater. <https://sparkle-project.org>,
<https://github.com/sparkle-project/Sparkle>. MIT License; Sparkle also
includes code under BSD-style licenses (bsdiff, sais-lite) listed in its
LICENSE file.

The full Sparkle LICENSE is shipped inside the app as
`CallTap.app/Contents/Resources/Sparkle-LICENSE.txt`, next to CallTap's own
`LICENSE.txt`.

## Ideas credited

No code from these projects is included. Their published designs informed
ours, and they are credited here as their licenses ask and as a thank-you.

| Project | License | What we learned from it |
|---|---|---|
| [insidegui/AudioCap](https://github.com/insidegui/AudioCap) | BSD-2-Clause | Recording one process's output with a Core Audio process tap wrapped in a private aggregate device. (CallTap does not use its private TCC preflight.) |
| [tobi/recorder](https://github.com/tobi/recorder) | MIT | A watchdog for process taps that deliver all-zero buffers on recent macOS; copying samples to a lock-free ring buffer in the IO callback. |
| [jhammant/maccap](https://github.com/jhammant/maccap) | MIT | Checking the delivered frame rate against the device's declared sample rate; warning when the remote side stays silent; dropping speakerphone echo from the local transcript. |
| [pasrom/meeting-transcriber](https://github.com/pasrom/meeting-transcriber) | MIT | Power assertions as permission-free meeting hints (the WebRTC "active PeerConnections" assertion, assertion IDs to split back-to-back Teams calls); Safari meetings through `com.apple.WebKit.GPU`. |

If CallTap ever includes a snippet from a permissively licensed project, the
snippet's file names its source and this table gains the license notice.

## Apple frameworks

Core Audio, AVFoundation, Speech (`SpeechAnalyzer`, `SFSpeechRecognizer`),
Foundation Models, SwiftUI and AppKit are part of macOS and are not
redistributed.

## Fonts and artwork

The app icon and the disk-image background are drawn by
`scripts/make-icon.swift` and `scripts/make-dmg-background.swift` in this
repository and are covered by CallTap's MIT License. No SF Symbols are used in
the icon.

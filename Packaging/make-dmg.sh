#!/bin/zsh
# Wraps a built CallTap.app into a compressed, laid-out DMG with hdiutil only.
#
#   Packaging/make-dmg.sh [--app <path>] [--out <dir>] [--sign <cert SHA-1>]
#                         [--keychain <path>] [--no-layout]
#
# Default: build/CallTap.app → build/CallTap-<version>.dmg.
# The window shows the app, an Applications link and a background
# (Packaging/dmg/background.tiff, drawn by scripts/make-dmg-background.swift)
# that explains Open Anyway. Finder lays the window out through AppleScript;
# --no-layout skips that (plain window, same contents), for machines where
# Finder cannot be scripted. --sign signs the DMG itself with the release
# cert; the app inside must already be signed (Packaging/build-app.sh).
set -euo pipefail
cd "$(dirname "$0")/.."

app=build/CallTap.app; out=build; identity=""; keychain=""; layout=1
while (( $# )); do
  case "$1" in
    --app) app="${2:?}"; shift ;;
    --out) out="${2:?}"; shift ;;
    --sign) identity="${2:?}"; shift ;;
    --keychain) keychain="${2:?}"; shift ;;
    --no-layout) layout=0 ;;
    -h|--help) sed -n '2,13p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

[[ -d "$app" ]] || { echo "no app at $app; run Packaging/build-app.sh first" >&2; exit 1; }
codesign --verify --strict "$app"
app_name="${app:t}"
volume="${app_name%.app}"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
dmg="$out/${volume// /-}-$version.dmg"
background=Packaging/dmg/background.tiff
[[ -f "$background" ]] || { echo "missing $background; run scripts/make-dmg-background.swift" >&2; exit 1; }

if [[ -e "/Volumes/$volume" ]]; then
  echo "/Volumes/$volume is already mounted; eject it first (Finder would lay out the wrong window)" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/calltap-dmg.XXXXXX")"
device=""
cleanup() {
  [[ -n "$device" ]] && hdiutil detach "$device" -force -quiet 2>/dev/null || true
  mv "$work" "$HOME/.Trash/calltap-dmg-$(date +%s)-$$" 2>/dev/null || true
}
trap cleanup EXIT

# --- stage -----------------------------------------------------------------
stage="$work/stage"
mkdir -p "$stage/.background"
ditto "$app" "$stage/$app_name"
ln -s /Applications "$stage/Applications"
cp "$background" "$stage/.background/background.tiff"

size_mb=$(( $(du -sm "$stage" | cut -f1) + 20 ))
hdiutil create -quiet -volname "$volume" -srcfolder "$stage" -fs HFS+ \
  -format UDRW -size "${size_mb}m" "$work/rw.dmg"

# --- lay out ---------------------------------------------------------------
device="$(hdiutil attach -readwrite -noverify -noautoopen "$work/rw.dmg" | awk '/Apple_HFS/ {print $1; exit}')"
mount="/Volumes/$volume"
[[ -d "$mount" ]] || { echo "volume did not mount at $mount" >&2; exit 1; }

if (( layout )); then
  # Window 660 × 440 content (plus a 28 pt title bar); icon positions match
  # the background drawing (scripts/make-dmg-background.swift).
  if ! /usr/bin/osascript <<EOF
tell application "Finder"
  tell disk "$volume"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 860, 588}
    set opts to icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 128
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "$app_name" of container window to {165, 150}
    set position of item "Applications" of container window to {495, 150}
    close
    open
    update without registering applications
    delay 1
    close
  end tell
end tell
EOF
  then
    echo "warning: Finder layout failed; the DMG will open as a plain window" >&2
  fi
  # Finder writes .DS_Store asynchronously.
  for _ in {1..20}; do [[ -f "$mount/.DS_Store" ]] && break; sleep 0.5; done
fi

# Volume icon. Added after the Finder step: Finder's update on macOS 27
# deletes an invisible .VolumeIcon.icns it finds on the volume.
if [[ -f "$app/Contents/Resources/AppIcon.icns" ]] && setfile="$(xcrun -f SetFile 2>/dev/null)"; then
  cp "$app/Contents/Resources/AppIcon.icns" "$mount/.VolumeIcon.icns"
  "$setfile" -a V "$mount/.VolumeIcon.icns"
  "$setfile" -a C "$mount"
fi

chmod -Rf go-w "$mount" 2>/dev/null || true
sync
for attempt in {1..5}; do
  hdiutil detach "$device" -quiet && { device=""; break; }
  sleep 2
done
[[ -z "$device" ]] || { echo "could not detach $device" >&2; exit 1; }

# --- compress, sign, verify ------------------------------------------------
mkdir -p "$out" "$HOME/.Trash"
if [[ -e "$dmg" ]]; then mv "$dmg" "$HOME/.Trash/${dmg:t:r}-$(date +%s).dmg"; fi
hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$dmg"
if [[ -n "$identity" && "$identity" != "-" ]]; then
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
  sign_args=(--force --timestamp --identifier "$bundle_id.dmg" -s "$identity")
  [[ -n "$keychain" ]] && sign_args+=(--keychain "$keychain")
  codesign "${sign_args[@]}" "$dmg"
fi
hdiutil verify -quiet "$dmg"
echo "built $dmg"
shasum -a 256 "$dmg"

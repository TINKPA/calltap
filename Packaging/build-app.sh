#!/bin/zsh
# Builds CallTap.app from the Swift package.
#   Packaging/build-app.sh [--debug] [--install] [--sign <identity>]
# Default: release build, ad-hoc signed, into build/CallTap.app.
# --install copies it to ~/Applications (moving any old copy to the Trash first).
set -euo pipefail
cd "$(dirname "$0")/.."

config=release; install=0; identity="-"
while (( $# )); do
  case "$1" in
    --debug) config=debug ;;
    --install) install=1 ;;
    --sign) identity="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

swift build -c "$config" --product CallTapApp
bin="$(swift build -c "$config" --show-bin-path)"

app=build/CallTap.app
if [[ -e "$app" ]]; then mv "$app" "$HOME/.Trash/CallTap-build-$(date +%s).app"; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources" "$app/Contents/Helpers"

cp "$bin/CallTapApp" "$app/Contents/MacOS/CallTap"
cp App/Info.plist "$app/Contents/Info.plist"
for b in "$bin"/*.bundle(N); do cp -R "$b" "$app/Contents/Resources/"; done
[[ -d "$bin/Sparkle.framework" ]] && ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
[[ -f App/AppIcon.icns ]] && cp App/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
if [[ -x "$bin/calltap" ]]; then cp "$bin/calltap" "$app/Contents/Helpers/calltap"; fi
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/CallTap" 2>/dev/null || true

# Sign inside-out. Never --deep, never -o library (§9).
sign() { codesign --force --options runtime --timestamp=none -s "$identity" "$@"; }
if [[ -d "$app/Contents/Frameworks/Sparkle.framework" ]]; then
  fw="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
  for x in "$fw"/XPCServices/*.xpc(N) "$fw/Autoupdate" "$fw/Updater.app"; do [[ -e "$x" ]] && sign "$x"; done
  sign "$app/Contents/Frameworks/Sparkle.framework"
fi
[[ -f "$app/Contents/Helpers/calltap" ]] && sign --entitlements Packaging/entitlements.plist "$app/Contents/Helpers/calltap"
sign --entitlements Packaging/entitlements.plist "$app"
codesign --verify --strict "$app"
echo "built $app ($config, identity $identity)"

if (( install )); then
  dest="$HOME/Applications/CallTap.app"
  mkdir -p "$HOME/Applications"
  if [[ -e "$dest" ]]; then mv "$dest" "$HOME/.Trash/CallTap-$(date +%s).app"; fi
  ditto "$app" "$dest"
  echo "installed $dest"
fi

#!/bin/zsh
# Builds CallTap.app from the Swift package (docs/ARCHITECTURE.md §9).
#
#   Packaging/build-app.sh [--debug] [--universal] [--dev] [--install]
#                          [--sign <cert SHA-1 | identity>] [--keychain <path>]
#                          [--no-timestamp] [--version <x.y.z>]
#
# Default: release build for this Mac's architecture, ad-hoc signed, into
# build/CallTap.app.
#   --debug        debug configuration
#   --universal    arm64 + x86_64 (what release.yml ships)
#   --dev          bundle ID <id>.dev and name "CallTap Dev", so a local build
#                  never shares a TCC identity with an installed release
#   --install      move the app to ~/Applications (an old copy goes to the Trash),
#                  so Spotlight and Launchpad list one CallTap, not a build/ copy too
#   --sign <id>    codesign identity; pass the cert SHA-1 so a second cert with
#                  the same name can never be picked. "-" (default) = ad-hoc.
#   --keychain <k> keychain holding the identity (CI uses a temporary one)
#   --no-timestamp skip Apple's timestamp server (offline signing)
#   --version <v>  CFBundleShortVersionString; default: latest v* git tag,
#                  else the value in App/Info.plist
# CFBundleVersion is always the commit count, so every commit sorts after the
# one before it (Sparkle compares CFBundleVersion). Needs a full clone.
# Environment: SPARKLE_PUBLIC_ED_KEY, if set, becomes SUPublicEDKey.
set -euo pipefail
cd "$(dirname "$0")/.."

config=release; install=0; identity="-"; keychain=""; timestamp=1
universal=0; dev=0; version=""
while (( $# )); do
  case "$1" in
    --debug) config=debug ;;
    --universal) universal=1 ;;
    --dev) dev=1 ;;
    --install) install=1 ;;
    --sign) identity="${2:?--sign needs an identity}"; shift ;;
    --keychain) keychain="${2:?--keychain needs a path}"; shift ;;
    --no-timestamp) timestamp=0 ;;
    --version) version="${2:?--version needs a value}"; shift ;;
    -h|--help) sed -n '2,23p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

# --- version ---------------------------------------------------------------
plist_get() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
if [[ -z "$version" ]]; then
  tag="$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)"
  version="${tag#v}"
  [[ -n "$version" ]] || version="$(plist_get CFBundleShortVersionString App/Info.plist)"
fi
version="${version#v}"
if [[ ! "$version" =~ '^[0-9]+(\.[0-9]+){0,2}(-[0-9A-Za-z.]+)?$' ]]; then
  echo "version '$version' is not x.y.z" >&2; exit 2
fi
build_number="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
if [[ "$(git rev-parse --is-shallow-repository 2>/dev/null)" == true ]]; then
  echo "warning: shallow clone, CFBundleVersion $build_number is too low; fetch full history" >&2
fi

# --- build -----------------------------------------------------------------
arch_args=()
(( universal )) && arch_args=(--arch arm64 --arch x86_64)
swift build -c "$config" "${arch_args[@]}" --product CallTapApp
swift build -c "$config" "${arch_args[@]}" --product calltap
bin="$(swift build -c "$config" "${arch_args[@]}" --show-bin-path)"

bundle_id="$(plist_get CFBundleIdentifier App/Info.plist)"
name=CallTap
if (( dev )); then bundle_id="$bundle_id.dev"; name="CallTap Dev"; fi

app="build/$name.app"
mkdir -p build "$HOME/.Trash"   # a fresh CI account may have no Trash yet
if [[ -e "$app" ]]; then mv "$app" "$HOME/.Trash/$name-build-$(date +%s).app"; fi
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources" "$contents/Helpers"

cp "$bin/CallTapApp" "$contents/MacOS/CallTap"
cp App/Info.plist "$contents/Info.plist"
# Resource bundles of the shipped targets; test targets' bundles stay out.
for b in "$bin"/*.bundle(N); do
  [[ "${b:t:r}" == *Tests ]] && continue
  cp -R "$b" "$contents/Resources/"
done
[[ -d "$bin/Sparkle.framework" ]] && ditto "$bin/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
cp "$bin/calltap" "$contents/Helpers/calltap"
# The helper finds the package's resource bundles next to itself.
for b in "$contents/Resources"/*.bundle(N); do ln -s "../Resources/${b:t}" "$contents/Helpers/${b:t}"; done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$contents/MacOS/CallTap" 2>/dev/null || true

info="$contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$info"
plutil -replace CFBundleVersion -string "$build_number" "$info"
plutil -replace CFBundleIdentifier -string "$bundle_id" "$info"
plutil -replace CFBundleName -string "$name" "$info"
plutil -replace CFBundleDisplayName -string "$name" "$info"
# App/Info.plist names the icon (CFBundleIconFile = AppIcon).
if [[ -f App/AppIcon.icns ]]; then
  cp App/AppIcon.icns "$contents/Resources/AppIcon.icns"
else
  echo "warning: App/AppIcon.icns missing; the app has no icon" >&2
  plutil -remove CFBundleIconFile "$info" 2>/dev/null || true
fi
# Localized permission prompts (usage descriptions).
for lproj in App/InfoPlist/*.lproj(N); do
  mkdir -p "$contents/Resources/${lproj:t}"
  cp "$lproj/InfoPlist.strings" "$contents/Resources/${lproj:t}/InfoPlist.strings"
done
# Licence notices travel with the binaries (docs/THIRD_PARTY.md).
cp LICENSE "$contents/Resources/LICENSE.txt"
sparkle_license=.build/artifacts/sparkle/Sparkle/LICENSE
[[ -f "$sparkle_license" ]] && cp "$sparkle_license" "$contents/Resources/Sparkle-LICENSE.txt"
# Only a real key is written: Sparkle refuses updates without one, which is
# the right failure for a local build. App/Info.plist never carries it.
if [[ -n "${SPARKLE_PUBLIC_ED_KEY:-}" ]]; then
  plutil -replace SUPublicEDKey -string "$SPARKLE_PUBLIC_ED_KEY" "$info"
fi
plutil -lint -s "$info"

# --- sign, inside-out. Never --deep, never -o library (§9). ----------------
sign_args=(--force --options runtime -s "$identity")
[[ -n "$keychain" ]] && sign_args+=(--keychain "$keychain")
if [[ "$identity" == "-" ]] || (( ! timestamp )); then
  sign_args+=(--timestamp=none)
else
  sign_args+=(--timestamp)
fi
sign() { codesign "${sign_args[@]}" "$@"; }

fw="$contents/Frameworks/Sparkle.framework"
if [[ -d "$fw" ]]; then
  v="$fw/Versions/B"
  [[ -e "$v/XPCServices/Installer.xpc" ]] && sign "$v/XPCServices/Installer.xpc"
  [[ -e "$v/XPCServices/Downloader.xpc" ]] && sign --preserve-metadata=entitlements "$v/XPCServices/Downloader.xpc"
  sign "$v/Autoupdate"
  sign "$v/Updater.app"
  sign "$fw"
fi
sign --identifier "$bundle_id.cli" --entitlements Packaging/entitlements.plist "$contents/Helpers/calltap"
sign --entitlements Packaging/entitlements.plist "$app"
codesign --verify --strict --deep "$app"   # --deep is fine for verifying, never for signing

echo "built $app  $version ($build_number)  $config$( (( universal )) && echo ', universal')  identity $identity"
# The designated requirement TCC and Sparkle match updates against. Ad-hoc
# builds only have an implicit cdhash DR, which changes on every build.
codesign -d -r- "$app" 2>&1 | sed -n 's/^#* *designated => /DR: /p'

if (( install )); then
  dest="$HOME/Applications/$name.app"
  mkdir -p "$HOME/Applications"
  if [[ -e "$dest" ]]; then mv "$dest" "$HOME/.Trash/$name-$(date +%s).app"; fi
  mv "$app" "$dest"
  echo "installed $dest"
fi

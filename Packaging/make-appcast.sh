#!/bin/zsh
# Adds a release DMG to the Sparkle appcast with Sparkle's own generate_appcast.
#
#   SPARKLE_ED_PRIVATE_KEY=… Packaging/make-appcast.sh --dmg build/CallTap-1.2.0.dmg \
#       --feed-dir <dir holding the current appcast.xml, or empty> [--notes <file.md>]
#       [--download-url-prefix <url>]
#
# Writes <feed-dir>/appcast.xml: the existing items plus one new item for the
# DMG, EdDSA-signed. Only appcast.xml is meant to be published (GitHub Pages,
# the SUFeedURL in App/Info.plist); the DMG itself lives on GitHub Releases,
# which is what the default download URL prefix points at.
#
# The private EdDSA key comes only from SPARKLE_ED_PRIVATE_KEY (a GitHub secret
# in CI). This script never creates keys and never reads the login keychain;
# the author makes the key pair once, as docs/SIGNING.md describes.
# generate_appcast comes from the Sparkle SwiftPM artifact, so run
# `swift build` (or `swift package resolve`) first.
set -euo pipefail
cd "$(dirname "$0")/.."

dmg=""; feed=""; notes=""; prefix=""
repo="${GITHUB_REPOSITORY:-tinkpa/calltap}"
while (( $# )); do
  case "$1" in
    --dmg) dmg="${2:?}"; shift ;;
    --feed-dir) feed="${2:?}"; shift ;;
    --notes) notes="${2:?}"; shift ;;
    --download-url-prefix) prefix="${2:?}"; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
[[ -f "$dmg" ]] || { echo "--dmg <file> is required" >&2; exit 2; }
[[ -n "$feed" ]] || { echo "--feed-dir <dir> is required" >&2; exit 2; }
if [[ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
  echo "SPARKLE_ED_PRIVATE_KEY is not set; refusing to fall back to the keychain" >&2
  exit 1
fi

tool=.build/artifacts/sparkle/Sparkle/bin/generate_appcast
[[ -x "$tool" ]] || { echo "missing $tool; run 'swift package resolve' first" >&2; exit 1; }

# CallTap-1.2.0.dmg → 1.2.0
base="${dmg:t:r}"
version="${base#*-}"
[[ -n "$prefix" ]] || prefix="https://github.com/$repo/releases/download/v$version/"

mkdir -p "$feed"
# generate_appcast reads every archive in the folder, so give it a folder
# with only the new DMG and the current feed, then copy the feed back.
work="$(mktemp -d "${TMPDIR:-/tmp}/calltap-appcast.XXXXXX")"
trap 'mv "$work" "$HOME/.Trash/calltap-appcast-$(date +%s)-$$" 2>/dev/null || true' EXIT
cp "$dmg" "$work/"
[[ -f "$feed/appcast.xml" ]] && cp "$feed/appcast.xml" "$work/appcast.xml"
[[ -n "$notes" ]] && cp "$notes" "$work/$base.${notes:e}"

print -r -- "$SPARKLE_ED_PRIVATE_KEY" | "$tool" \
  --ed-key-file - \
  --download-url-prefix "$prefix" \
  --link "https://github.com/$repo" \
  --full-release-notes-url "https://github.com/$repo/releases" \
  --embed-release-notes \
  --maximum-deltas 0 \
  -o "$work/appcast.xml" \
  "$work"

grep -q "sparkle:edSignature" "$work/appcast.xml" || { echo "appcast has no EdDSA signature" >&2; exit 1; }
grep -q "<sparkle:shortVersionString>$version</sparkle:shortVersionString>" "$work/appcast.xml" \
  || { echo "appcast has no item for $version" >&2; exit 1; }
cp "$work/appcast.xml" "$feed/appcast.xml"
echo "updated $feed/appcast.xml with $version"

#!/bin/zsh
# Prints the tap's Casks/calltap.rb for one release.
#   Packaging/homebrew/render-cask.sh <version> <dmg>
# The SHA-256 is computed from the DMG that was uploaded to the release.
set -euo pipefail
version="${1:?usage: $0 <version> <dmg>}"
dmg="${2:?usage: $0 <version> <dmg>}"
sha="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
template="${0:A:h}/calltap.rb"
# Drop the template's header comment (it describes the template, not the cask).
sed -e '/^# /d' -e "s/__VERSION__/${version}/" -e "s/__SHA256__/${sha}/" "$template"

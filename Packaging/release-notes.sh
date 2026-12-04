#!/bin/zsh
# Prints Markdown release notes for a tag: the commits since the previous tag,
# then the first-launch steps every new user needs.
#   Packaging/release-notes.sh v1.2.0
# Used for the GitHub release body and, embedded, for Sparkle's update window.
set -euo pipefail
cd "$(dirname "$0")/.."
tag="${1:?usage: $0 <tag>}"
previous="$(git describe --tags --match 'v[0-9]*' --abbrev=0 "$tag^" 2>/dev/null || true)"
range="${previous:+$previous..}$tag"

print "## Changes"
print
git log --no-merges --pretty='- %s' "$range"
print
print "## Install"
print
print "Download \`CallTap-${tag#v}.dmg\`, drag CallTap to Applications, or run"
print "\`brew install --cask tinkpa/tap/calltap\`."
print
print "CallTap is signed but not notarized. The first launch on macOS 15 or later"
print "needs System Settings › Privacy & Security › **Open Anyway** (right-click ›"
print "Open is not enough). Updates keep that approval and your permissions."
print "See [docs/INSTALL.md](https://github.com/${GITHUB_REPOSITORY:-tinkpa/calltap}/blob/main/docs/INSTALL.md)."

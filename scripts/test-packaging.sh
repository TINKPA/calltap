#!/bin/zsh
# Checks the release scripts that need no build, signing material or network:
#   scripts/test-packaging.sh
# Run by ci.yml (lint job). Each check prints "ok <name>" or stops with an error.
set -euo pipefail
root="${0:A:h:h}"
work="$(mktemp -d "${TMPDIR:-/tmp}/calltap-packaging-test.XXXXXX")"
trap 'mkdir -p "$HOME/.Trash"; mv "$work" "$HOME/.Trash/calltap-packaging-test-$(date +%s)-$$" 2>/dev/null || true' EXIT

fail() { print -r -- "FAIL $1" >&2; exit 1; }

# --- release-notes.sh: a final release's notes start at the previous final ---
# release, not at a pre-release in between (pre-releases never reach the
# appcast or the tap, so their changes are new to everyone updating).
repo="$work/repo"
mkdir -p "$repo/Packaging"
cp "$root/Packaging/release-notes.sh" "$repo/Packaging/"
(
  cd "$repo"
  git init -q
  git config user.name test; git config user.email test@example.invalid
  commit() { git commit -q --allow-empty -m "$1"; }
  commit "first"; git tag v1.0.0
  commit "feature A"; git tag v1.1.0-beta.1
  commit "feature B"; git tag v1.1.0
  commit "feature C"; git tag v1.2.0-beta.1
)
notes="$(cd "$repo" && GITHUB_REPOSITORY=example/calltap Packaging/release-notes.sh v1.1.0)"
[[ "$notes" == *"- feature A"* && "$notes" == *"- feature B"* ]] \
  || fail "release-notes: v1.1.0 must list the changes since v1.0.0, beta included"
[[ "$notes" != *"- first"* ]] || fail "release-notes: v1.1.0 must not list v1.0.0's changes"
beta="$(cd "$repo" && Packaging/release-notes.sh v1.2.0-beta.1)"
[[ "$beta" == *"- feature C"* && "$beta" != *"- feature B"* ]] \
  || fail "release-notes: a pre-release starts at the previous tag"
first="$(cd "$repo" && Packaging/release-notes.sh v1.0.0)"
[[ "$first" == *"- first"* ]] || fail "release-notes: the first release lists everything"
print "ok release-notes"

# --- signing-identity.sh: reads docs/SIGNING.md, refuses the placeholder -------
sha="0123456789ABCDEF0123456789ABCDEF01234567"
cat > "$work/signing.md" <<EOF
- Certificate SHA-1: \`$sha\`
- Designated requirement: \`identifier "io.github.tinkpa.calltap" and certificate leaf = H"${sha:l}"\`
EOF
[[ "$(SIGNING_MD="$work/signing.md" "$root/Packaging/signing-identity.sh" sha1)" == "$sha" ]] \
  || fail "signing-identity: sha1"
[[ "$(SIGNING_MD="$work/signing.md" "$root/Packaging/signing-identity.sh" dr)" == *"H\"${sha:l}\""* ]] \
  || fail "signing-identity: dr"
if "$root/Packaging/signing-identity.sh" sha1 >/dev/null 2>&1; then
  # The real file may hold the real SHA-1 once it is recorded; then it must be valid.
  [[ "$("$root/Packaging/signing-identity.sh" sha1)" =~ '^[0-9A-F]{40}$' ]] || fail "signing-identity: docs/SIGNING.md"
fi
sed 's/certificate leaf = H"[0-9a-f]*"/certificate leaf = H"ffff"/' "$work/signing.md" > "$work/bad.md"
if SIGNING_MD="$work/bad.md" "$root/Packaging/signing-identity.sh" dr >/dev/null 2>&1; then
  fail "signing-identity: a DR naming another certificate must be refused"
fi
print "ok signing-identity"

# --- render-cask.sh: fills version and SHA-256, stays valid Ruby ---------------
print -n "dmg" > "$work/CallTap-1.2.0.dmg"
"$root/Packaging/homebrew/render-cask.sh" 1.2.0 "$work/CallTap-1.2.0.dmg" > "$work/calltap.rb"
grep -q 'version "1.2.0"' "$work/calltap.rb" || fail "render-cask: version"
grep -q "sha256 \"$(shasum -a 256 "$work/CallTap-1.2.0.dmg" | cut -d' ' -f1)\"" "$work/calltap.rb" \
  || fail "render-cask: sha256"
if grep -q '__' "$work/calltap.rb"; then fail "render-cask: placeholder left"; fi
ruby -c "$work/calltap.rb" > /dev/null || fail "render-cask: ruby syntax"
print "ok render-cask"

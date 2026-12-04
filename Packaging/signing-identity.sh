#!/bin/zsh
# Reads the release signing identity recorded in docs/SIGNING.md, the single
# place it is written down, and checks builds against it (ARCHITECTURE §9).
#
#   Packaging/signing-identity.sh sha1           print the release cert SHA-1
#   Packaging/signing-identity.sh dr             print the expected designated requirement
#   Packaging/signing-identity.sh verify <app>   fail unless <app>'s DR equals it
#
# A build whose DR differs would lose every user's permissions and could not
# update through Sparkle, so release.yml stops on a mismatch.
# SIGNING_MD overrides the file (used to test this script).
set -euo pipefail
cd "$(dirname "$0")/.."
doc="${SIGNING_MD:-docs/SIGNING.md}"

field() {
  # Lines look like:  - Certificate SHA-1: `ABCD…`
  sed -n "s/^- $1: \`\\(.*\\)\`\$/\\1/p" "$doc" | head -n 1
}

sha1() {
  local value; value="$(field 'Certificate SHA-1')"
  if [[ ! "$value" =~ '^[0-9A-Fa-f]{40}$' ]]; then
    echo "$doc has no release certificate SHA-1 yet (found '$value'); see its 'Recording the identity' section" >&2
    exit 1
  fi
  print -r -- "${value:u}"
}

dr() {
  local value; value="$(field 'Designated requirement')"
  local hash; hash="$(sha1)"
  if [[ "$value" != *"certificate leaf = H\"${hash:l}\""* ]]; then
    echo "$doc: the designated requirement does not name the certificate SHA-1 ${hash}" >&2
    exit 1
  fi
  print -r -- "$value"
}

case "${1:-}" in
  sha1) sha1 ;;
  dr) dr ;;
  verify)
    app="${2:?usage: $0 verify <app>}"
    expected="$(dr)"
    actual="$(codesign -d -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
    if [[ "$actual" != "$expected" ]]; then
      echo "designated requirement mismatch" >&2
      echo "  expected: $expected" >&2
      echo "  built:    ${actual:-<none, ad-hoc signed?>}" >&2
      exit 1
    fi
    echo "DR ok: $actual"
    ;;
  *) sed -n '2,11p' "$0" >&2; exit 2 ;;
esac

#!/usr/bin/env bash
# Run in release CI after wiring the helper. The next command after the
# set/ROOT/PROFILE/APP setup must be: source "$ROOT/scripts/notarize.sh"
# Inspect release.sh without executing it or contacting Apple.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
release="$SCRIPT_DIR/release.sh"

"$BASH" "$SCRIPT_DIR/test_notarize.sh"
"$BASH" -n "$release"

awk '
  /^[[:space:]]*(#|$)/ { next }
  { statement++ }
  statement == 1 && $0 == "set -euo pipefail" { setup++ }
  statement == 2 && /^ROOT=".*"$/ { setup++ }
  statement == 3 && /^PROFILE=".*"$/ { setup++ }
  statement == 4 && /^APP=".*"$/ { setup++ }
  $0 == "source \"$ROOT/scripts/notarize.sh\"" {
    sources++
    if (statement == 5 && setup == 4) wired = 1
  }
  /^[[:space:]]*(function[[:space:]]+notarize([[:space:](]|$)|notarize[[:space:]]*\()/ { shadowed = 1 }
  $0 == "notarize \"$ZIP\" app" { app = 1 }
  $0 == "notarize \"$DMG\" dmg" { dmg = 1 }
  END {
    if (!wired || sources != 1) {
      print "[release-tooling] FAIL load scripts/notarize.sh once, directly after release setup"
      failed = 1
    }
    if (shadowed) {
      print "[release-tooling] FAIL remove the local notarize function from release.sh"
      failed = 1
    }
    if (!app || !dmg) {
      print "[release-tooling] FAIL release.sh must call notarize for both the app and DMG"
      failed = 1
    }
    exit failed
  }
' "$release" >&2

printf '[release-tooling] PASS release.sh uses the tested helper for the app and DMG\n'

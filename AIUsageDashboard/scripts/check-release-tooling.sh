#!/usr/bin/env bash
# Run in release CI after wiring the helper. Inspect release.sh (or a test
# fixture passed as the first argument) without executing it or contacting Apple.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
release="${1:-$SCRIPT_DIR/release.sh}"

"$BASH" "$SCRIPT_DIR/test_notarize.sh"
"$BASH" -n "$release"

awk '
  /^[[:space:]]*ROOT=/ && !root_line { root_line = NR }
  /^[[:space:]]*(source|\.)[[:space:]]+"\$ROOT\/scripts\/notarize\.sh"([[:space:]]+#.*)?[[:space:]]*$/ {
    sources++
    source_line = NR
  }
  /^[[:space:]]*(function[[:space:]]+notarize([[:space:](]|$)|notarize[[:space:]]*\()/ {
    shadowed = 1
    next
  }
  /^[[:space:]]*notarize([[:space:]]|$)/ && !first_call { first_call = NR }
  $0 == "notarize \"$ZIP\" app" { app = 1 }
  $0 == "notarize \"$DMG\" dmg" { dmg = 1 }
  END {
    if (sources != 1 || !root_line || source_line <= root_line || !first_call || source_line >= first_call) {
      print "[release-tooling] FAIL load scripts/notarize.sh once, after setting ROOT and before the first notarize call"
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

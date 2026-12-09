#!/usr/bin/env bash
# Inspect final signed bytes, not build settings: release code must not carry
# com.apple.security.get-task-allow, including an explicitly false value.
# Called only for hardened releases by verify-app.sh; also usable on ad-hoc
# fixtures without requiring a Developer ID identity or a Keychain profile.
set -euo pipefail

fail() { echo "check-no-gta: FAIL — $*" >&2; exit 1; }
[ "$#" = 1 ] || fail 'usage: check-no-gta.sh /path/to/Tokei.app'
[ -d "$1/Contents" ] || fail "no app bundle at $1"
APP="$(cd "$1" && pwd)"

# Every nested bundle's signature is on its principal Mach-O file. Inspect all
# Mach-O files as well as the outer bundle, including dylibs and files without
# execute permission. Do not follow framework aliases and check them twice.
FILES="$(mktemp -t tokei-code-items)"
trap 'rm -f "$FILES"' EXIT
find "$APP/Contents" -type f -print0 >"$FILES" || fail 'cannot enumerate nested code'
ITEMS=("$APP")
while IFS= read -r -d '' ITEM; do
  [ -r "$ITEM" ] || fail "cannot read nested file: ${ITEM#"$APP/"}"
  MAGIC_BYTES="$(od -An -tx1 -N4 "$ITEM")" || fail "cannot identify code: ${ITEM#"$APP/"}"
  # Match bytes directly: file(1)'s wording and magic database are not reliable.
  # A shared magic (for example Java's cafebabe) must reach codesign and fail.
  case "${MAGIC_BYTES//[[:space:]]/}" in
    feedfacf|cffaedfe|feedface|cefaedfe|cafebabe|bebafeca) ITEMS+=("$ITEM") ;;
  esac
done <"$FILES"

check_entitlements() {
  local name="$1" entitlements="$2"
  # codesign succeeds with empty stdout when a signed item has no entitlements.
  [ -n "$entitlements" ] || return 0
  python3 -c '
import plistlib
import sys

name = sys.argv[1]
try:
    entitlements = plistlib.loads(sys.stdin.buffer.read())
    if not isinstance(entitlements, dict):
        raise ValueError("entitlements are not a dictionary")
except (ValueError, plistlib.InvalidFileException) as error:
    sys.exit(f"check-no-gta: FAIL — invalid entitlements: {name}: {error}")
if "com.apple.security.get-task-allow" in entitlements:
    sys.exit(f"check-no-gta: FAIL — get-task-allow: {name}")
' "$name" <<<"$entitlements"
}

for ITEM in "${ITEMS[@]}"; do
  NAME="${ITEM#"$APP/"}"
  [ "$ITEM" != "$APP" ] || NAME='app bundle'
  ENTITLEMENTS="$(codesign -d --entitlements - --xml "$ITEM" 2>/dev/null)" || \
    fail "cannot read entitlements: $NAME"
  check_entitlements "$NAME" "$ENTITLEMENTS"
  # Keep the default-slice check above; the outer bundle's executable is also
  # a file item below. Every Mach-O slice has its own independent signature.
  [ "$ITEM" != "$APP" ] || continue
  ARCHS="$(lipo -archs "$ITEM" 2>/dev/null)" || fail "cannot read architectures: $NAME"
  [ -n "$ARCHS" ] || fail "cannot read architectures: $NAME"
  for ARCH in $ARCHS; do
    ENTITLEMENTS="$(codesign -d --arch "$ARCH" --entitlements - --xml "$ITEM" 2>/dev/null)" || \
      fail "cannot read entitlements: $NAME ($ARCH)"
    check_entitlements "$NAME ($ARCH)" "$ENTITLEMENTS"
  done
done

echo "check-no-gta: PASS no get-task-allow in ${#ITEMS[@]} code item(s)"

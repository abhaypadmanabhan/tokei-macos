#!/usr/bin/env bash
# Real codesign fixtures, ad-hoc identity only; no xcodebuild or Keychain access.
# Run: bash AIUsageDashboard/scripts/tests/test-check-no-gta.sh
# Acceptance: hardened verification rejects the outer app and nested code with
# get-task-allow; clean code passes the standalone check; dev verification stays
# unchanged. The existing ad-hoc/hardened guard still rejects a clean fixture.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$SCRIPT_DIR/check-no-gta.sh"
VERIFY="$SCRIPT_DIR/verify-app.sh"
SCRATCH="$(mktemp -d)"
trap '
  if [ -n "${CLI:-}" ] && [ -f "$CLI" ]; then
    chmod u+r "$CLI"
  fi
  rm -r "${SCRATCH:?}"
' EXIT
# The version gate needs a Git worktree. Supply disposable metadata so the
# same test reaches signing checks in prove-red's metadata-free source archive.
git init --quiet "$SCRATCH/repository"
export GIT_DIR="$SCRATCH/repository/.git"
GIT_WORK_TREE="$(cd "$SCRIPT_DIR/../.." && pwd)"
export GIT_WORK_TREE
APP="$SCRATCH/Tokei fixture.app"
HELPER_APP="$APP/Contents/Helpers/Nested helper.app"
LIBRARY="$APP/Contents/Frameworks/Fixture.framework"
CLI="$APP/Contents/Helpers/tokei"
VERSION="$(sed -n 's/^[[:space:]]*MARKETING_VERSION:[[:space:]]*"\([^" ]*\)".*/\1/p' "$SCRIPT_DIR/../project.yml" | head -1)"
[ -n "$VERSION" ] || { echo 'FAIL missing fixture version' >&2; exit 1; }

mkdir -p "$APP/Contents/MacOS" "$HELPER_APP/Contents/MacOS" "$LIBRARY"
printf '#include <stdio.h>\nint main(void) { puts("tokei %s"); return 0; }\n' "$VERSION" >"$SCRATCH/main.c"
clang "$SCRATCH/main.c" -o "$SCRATCH/main"
printf 'int fixture(void) { return 0; }\n' >"$SCRATCH/library.c"
clang -dynamiclib "$SCRATCH/library.c" -o "$LIBRARY/Fixture"
# Executable permission is not required for a dylib to be loaded.
chmod 644 "$LIBRARY/Fixture"
cp "$SCRATCH/main" "$APP/Contents/MacOS/Tokei"
cp "$SCRATCH/main" "$HELPER_APP/Contents/MacOS/Helper"
cp "$SCRATCH/main" "$CLI"

python3 - "$APP" "$HELPER_APP" "$LIBRARY" "$SCRATCH" <<'PYTHON'
from pathlib import Path
import plistlib
import sys

for bundle, executable, package in zip(sys.argv[1:4], ("Tokei", "Helper", "Fixture"), ("APPL", "APPL", "FMWK")):
    info = Path(bundle) / ("Resources/Info.plist" if package == "FMWK" else "Contents/Info.plist")
    info.parent.mkdir(parents=True, exist_ok=True)
    info.write_bytes(plistlib.dumps({
        "CFBundleIdentifier": f"test.tokei.fixture.{executable}",
        "CFBundleExecutable": executable,
        "CFBundlePackageType": package,
    }))
for name, entitlements in (
    ("debug", {"com.apple.security.get-task-allow": True}),
    ("false", {"com.apple.security.get-task-allow": False}),
    ("clean", {}),
):
    (Path(sys.argv[4]) / f"{name}.plist").write_bytes(plistlib.dumps(entitlements))
PYTHON

sign() {
  /usr/bin/codesign --force -s - --timestamp=none "$@" 2>"$SCRATCH/sign.log" || {
    cat "$SCRATCH/sign.log" >&2
    exit 1
  }
}

sign_all() {
  sign "$@" "$LIBRARY"
  sign "$@" "$HELPER_APP"
  sign "$@" "$CLI"
  sign "$@" "$APP"
}

run_case() {
  local name="$1" want="$2" expected="$3" result=0
  shift 3
  "$@" >"$SCRATCH/output" 2>&1 || result=$?
  if [ "$result" != "$want" ] || ! grep -Fq -- "$expected" "$SCRATCH/output"; then
    printf 'FAIL %s (exit %s, expected %s; missing diagnostic: %s)\n' "$name" "$result" "$want" "$expected" >&2
    cat "$SCRATCH/output" >&2
    exit 1
  fi
  printf 'PASS %s (exit %s)\n' "$name" "$result"
  # Keep actual guard output in the proof, not only the assertion result.
  if [ "$expected" != 'STATIC CHECKS PASSED' ]; then
    tail -n 1 "$SCRATCH/output"
  fi
}

# First case must fail by assertion on the old verifier, rather than just fail
# because the new standalone helper is absent in a prove-red checkout.
sign_all --options runtime
sign --options runtime --entitlements "$SCRATCH/debug.plist" "$APP"
run_case 'hardened verifier rejects outer debug entitlement' 1 'FAIL — get-task-allow: app bundle' \
  env TOKEI_VERIFY_SKIP_LAUNCH=1 TOKEI_VERIFY_KEYCHAIN_PROFILE=0 bash "$VERIFY" "$APP"

sign_all
run_case 'clean outer and nested code' 0 'PASS no get-task-allow' bash "$CHECK" "$APP"
sign --entitlements "$SCRATCH/clean.plist" "$APP"
run_case 'empty entitlements are allowed' 0 'PASS no get-task-allow' bash "$CHECK" "$APP"
sign --entitlements "$SCRATCH/debug.plist" "$APP"
run_case 'outer debug entitlement' 1 'FAIL — get-task-allow: app bundle' bash "$CHECK" "$APP"
sign --entitlements "$SCRATCH/false.plist" "$APP"
run_case 'the forbidden key is rejected even when false' 1 'FAIL — get-task-allow: app bundle' bash "$CHECK" "$APP"

sign --entitlements "$SCRATCH/debug.plist" "$CLI"
sign "$APP"
chmod 000 "$CLI"
run_case 'unreadable nested debug helper fails closed' 1 'cannot read nested file' bash "$CHECK" "$APP"
chmod 755 "$CLI"
run_case 'nested loose helper debug entitlement' 1 'FAIL — get-task-allow: Contents/Helpers/tokei' bash "$CHECK" "$APP"
sign "$CLI"
sign --entitlements "$SCRATCH/debug.plist" "$HELPER_APP"
sign "$APP"
run_case 'nested app debug entitlement' 1 'get-task-allow: Contents/Helpers/Nested helper.app' bash "$CHECK" "$APP"
sign "$HELPER_APP"
# macOS 15+ otherwise drops library entitlements even when explicitly supplied.
sign --force-library-entitlements --entitlements "$SCRATCH/debug.plist" "$LIBRARY"
sign "$APP"
run_case 'nested framework debug entitlement without execute permission' 1 'get-task-allow: Contents/Frameworks/Fixture.framework' bash "$CHECK" "$APP"

# A loose library must also be checked without a bundle or execute permission.
cp "$LIBRARY/Fixture" "$APP/Contents/Helpers/loose.dylib"
sign "$LIBRARY"
sign "$APP"
run_case 'loose dylib debug entitlement without execute permission' 1 'get-task-allow: Contents/Helpers/loose.dylib' bash "$CHECK" "$APP"
sign "$APP/Contents/Helpers/loose.dylib"
/usr/bin/codesign --remove-signature "$APP/Contents/Helpers/loose.dylib"
# Deliberately break the existing seal: signing the outer app would itself
# reject this unsigned child before our independent inspection could run.
run_case 'unsigned nested code fails closed' 1 'cannot read entitlements: Contents/Helpers/loose.dylib' bash "$CHECK" "$APP"
sign "$APP/Contents/Helpers/loose.dylib"
sign "$APP"
run_case 'all nested items clean after re-signing' 0 'PASS no get-task-allow' bash "$CHECK" "$APP"

# Use a real fat Mach-O with a real debug signature. An empty file(1) magic
# database makes file -b report "data" even for this signed executable.
# Detection must not depend on the caller's file(1) database or its wording.
FAT="$APP/Contents/Helpers/universal.bin"
/usr/bin/lipo -create "$SCRATCH/main" -output "$FAT"
sign --entitlements "$SCRATCH/debug.plist" "$FAT"
sign "$APP"
run_case 'file misclassifies the signed fat fixture without its magic database' 0 \
  'data' env MAGIC=/dev/null file -b "$FAT"
run_case 'fat debug helper is detected without a file magic database' 1 \
  'get-task-allow: Contents/Helpers/universal.bin' env MAGIC=/dev/null bash "$CHECK" "$APP"
sign "$FAT"
sign "$APP"
run_case 'clean fat helper passes without a file magic database' 0 \
  'PASS no get-task-allow' env MAGIC=/dev/null bash "$CHECK" "$APP"

# Universal binaries retain a separate signature for each architecture.
# The default arm64 slice is clean; only an explicit x86_64 inspection catches
# the forbidden entitlement in the other slice.
clang -arch arm64 "$SCRATCH/main.c" -o "$SCRATCH/arm64"
clang -arch x86_64 "$SCRATCH/main.c" -o "$SCRATCH/x86_64"
sign "$SCRATCH/arm64"
sign --entitlements "$SCRATCH/debug.plist" "$SCRATCH/x86_64"
/usr/bin/lipo -create "$SCRATCH/arm64" "$SCRATCH/x86_64" -output "$FAT"
sign "$APP"
run_case 'mixed universal helper rejects the debug entitlement in its x86_64 slice' 1 \
  'get-task-allow: Contents/Helpers/universal.bin (x86_64)' bash "$CHECK" "$APP"
sign "$FAT"
sign "$APP"
run_case 'clean arm64 and x86_64 slices pass' 0 \
  'PASS no get-task-allow' bash "$CHECK" "$APP"

# A failed or empty architecture lookup must not turn this fat file into an
# unchecked item. All signing and the other lipo calls still use real tools.
mkdir -p "$SCRATCH/lipo-shim"
cat >"$SCRATCH/lipo-shim/lipo" <<'LIPO'
#!/bin/bash
case "$2" in
  */Contents/Helpers/universal.bin)
    [ "${TOKEI_FIXTURE_LIPO_MODE:-fail}" = empty ] && exit 0
    exit 1
    ;;
esac
exec /usr/bin/lipo "$@"
LIPO
chmod +x "$SCRATCH/lipo-shim/lipo"
run_case 'fat architecture lookup failure fails closed' 1 \
  'cannot read architectures: Contents/Helpers/universal.bin' \
  env PATH="$SCRATCH/lipo-shim:$PATH" bash "$CHECK" "$APP"
run_case 'empty fat architecture list fails closed' 1 \
  'cannot read architectures: Contents/Helpers/universal.bin' \
  env TOKEI_FIXTURE_LIPO_MODE=empty PATH="$SCRATCH/lipo-shim:$PATH" bash "$CHECK" "$APP"

# Java class files share the fat Mach-O magic. A possible match must reach
# codesign and fail closed, rather than being skipped as a non-code resource.
mkdir -p "$APP/Contents/Resources"
printf '\xca\xfe\xba\xbe\x00\x00\x00\x34' >"$APP/Contents/Resources/Fixture.class"
sign "$APP"
run_case 'Java magic false match fails closed' 1 \
  'cannot read entitlements: Contents/Resources/Fixture.class' bash "$CHECK" "$APP"
rm "$APP/Contents/Resources/Fixture.class"
sign "$APP"

sign_all --options runtime
sign --options runtime --entitlements "$SCRATCH/debug.plist" "$HELPER_APP"
sign --options runtime "$APP"
run_case 'hardened verifier rejects nested debug entitlement' 1 'get-task-allow: Contents/Helpers/Nested helper.app' \
  env TOKEI_VERIFY_SKIP_LAUNCH=1 TOKEI_VERIFY_KEYCHAIN_PROFILE=0 bash "$VERIFY" "$APP"
sign_all --options runtime
run_case 'clean hardened fixture retains the existing ad-hoc guard' 1 'ad-hoc signature (no Team ID) combined with hardened runtime' \
  env TOKEI_VERIFY_SKIP_LAUNCH=1 TOKEI_VERIFY_KEYCHAIN_PROFILE=0 bash "$VERIFY" "$APP"
sign_all
sign --entitlements "$SCRATCH/debug.plist" "$APP"
run_case 'dev verification still allows debug entitlements' 0 'STATIC CHECKS PASSED' \
  env TOKEI_VERIFY_SKIP_LAUNCH=1 TOKEI_VERIFY_KEYCHAIN_PROFILE=0 bash "$VERIFY" "$APP"

echo 'PASS all get-task-allow signing checks (real ad-hoc signatures; no app launch)'

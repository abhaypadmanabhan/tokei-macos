#!/usr/bin/env bash
# test — regenerate the xcodeproj, then run the Core test suite.
# Requires xcodegen + xcodebuild. FAILS on any test failure.
GATE_NAME="test"; source "$(dirname "$0")/_lib.sh"
have xcodegen  || fail "xcodegen not installed (brew install xcodegen)"
have xcodebuild|| fail "xcodebuild not found (install Xcode command line tools)"
cd "$APP_DIR" || fail "missing $APP_DIR"

log "xcodegen generate"
xcodegen generate >/dev/null || fail "xcodegen generate failed"

log "xcodebuild test ($TEST_SCHEME)"
result_dir="$(mktemp -d)" || fail "could not create test result directory"
trap 'rm -r "${result_dir:?}"' EXIT
result_bundle="$result_dir/tests.xcresult"
# Live-corpus smoke suites stay skipped unless a manual run sets TOKEI_REAL_LOGS=1.
set -o pipefail
test_exit=0
out="$(xcodebuild -project "$XCODEPROJ" -scheme "$TEST_SCHEME" -destination "$DEST" \
  -resultBundlePath "$result_bundle" -quiet test 2>&1)" || test_exit=$?
# Diagnostic export must never change the xcodebuild pass/fail result.
xcrun xcresulttool export attachments --path "$result_bundle" \
  --output-path "$result_dir/att" >/dev/null 2>&1 || true
grep -rh 'peak growth bytes:' "$result_dir/att" 2>/dev/null || true
if [ "$test_exit" -ne 0 ]; then
  xcrun xcresulttool get test-results summary --path "$result_bundle" --format json >&2 || true
  printf '%s\n' "$out" | tail -60 >&2
  if [ "${CI:-}" = "true" ]; then
    # The quiet build log can omit XCTest assertion messages. Keep CI failures actionable.
    xcrun xcresulttool get test-results summary --path "$result_bundle" >&2 || true
  fi
  fail "tests failed ($TEST_SCHEME)"
fi
# surface the test summary line if present
printf '%s\n' "$out" | grep -Ei 'Test (Suite|Case).*(passed|failed)|Executed [0-9]+ test' | tail -5 || true
pass "tests passed ($TEST_SCHEME)"

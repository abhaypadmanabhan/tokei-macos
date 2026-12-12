#!/usr/bin/env bash
# lint — SwiftLint if available, else SKIP (WARN). Strict via STRICT_GATES=1.
GATE_NAME="lint"; source "$(dirname "$0")/_lib.sh"
have swiftlint || skip "swiftlint not installed (brew install swiftlint)"
cd "$APP_DIR" || fail "missing $APP_DIR"
lint_args=(lint --quiet)
if [ -f "$APP_DIR/.swiftlint-baseline.json" ]; then
  lint_args+=(--baseline .swiftlint-baseline.json)
fi
if [ -f "$REPO_ROOT/.swiftlint.yml" ] || [ -f "$APP_DIR/.swiftlint.yml" ]; then
  lint_args+=(--strict)
fi
swiftlint "${lint_args[@]}" || fail "swiftlint reported violations"
pass "swiftlint clean"

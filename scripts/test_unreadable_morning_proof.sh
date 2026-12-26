#!/usr/bin/env bash
# Exercise the documented Debug launch against a built app, without requesting permission.
set -euo pipefail
app_binary=${1:?usage: test_unreadable_morning_proof.sh /path/to/Tokei.app/Contents/MacOS/Tokei}
proof_log=${2:-$(mktemp)}
"$app_binary" -TokeiProofFixture demo -TokeiProofMorning YES -TokeiProofMorningUnreadable YES \
  -TokeiProofRoute popover -TokeiProofVisible YES -ApplePersistenceIgnoreState YES >"$proof_log" 2>&1 &
proof_pid=$!
trap 'kill "$proof_pid" 2>/dev/null || true; wait "$proof_pid" 2>/dev/null || true' EXIT
for ((attempt=0; attempt<30; attempt++)); do
  if grep -q 'MORNING-PROOF ' "$proof_log"; then break; fi
  if ! kill -0 "$proof_pid" 2>/dev/null; then break; fi
  sleep 1
done
cat "$proof_log"
grep -Fx "MORNING-PROOF Tokei can't read your plans this morning. Open Tokei to see which one needs attention." "$proof_log"
if grep 'MORNING-PROOF ' "$proof_log" | grep -Fv "MORNING-PROOF Tokei can't read your plans this morning. Open Tokei to see which one needs attention."; then
  echo 'FAIL: documented unreadable launch also took the normal briefing path' >&2
  exit 1
fi
echo 'PASS: documented launch reached the unreadable morning proof'

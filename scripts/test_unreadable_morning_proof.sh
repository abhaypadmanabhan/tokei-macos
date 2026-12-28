#!/usr/bin/env bash
# Exercise online/offline Debug launches without requesting notification permission.
set -euo pipefail
app_binary=${1:?usage: test_unreadable_morning_proof.sh /path/to/Tokei.app/Contents/MacOS/Tokei}
proof_log=${2:-$(mktemp)}
proof_pid=
stop_proof() {
  if [ -n "$proof_pid" ]; then
    kill "$proof_pid" 2>/dev/null || true
    wait "$proof_pid" 2>/dev/null || true
    proof_pid=
  fi
}
trap stop_proof EXIT
for mode in online offline; do
  offline=NO
  [ "$mode" != offline ] || offline=YES
  log="$proof_log.$mode"
  "$app_binary" -TokeiProofFixture demo -TokeiProofMorning YES -TokeiProofMorningUnreadable YES \
    -TokeiProofMorningOffline "$offline" -TokeiProofRoute popover -TokeiProofVisible YES \
    -ApplePersistenceIgnoreState YES >"$log" 2>&1 &
  proof_pid=$!
  for ((attempt=0; attempt<30; attempt++)); do
    if grep -q 'MORNING-PROOF' "$log"; then break; fi
    if ! kill -0 "$proof_pid" 2>/dev/null; then break; fi
    sleep 1
  done
  stop_proof
  cat "$log"
  if [ "$mode" = online ]; then
    grep -Fx "MORNING-PROOF Tokei can't read your plans this morning. Open Tokei to see which one needs attention." "$log"
    [ "$(grep -c '^MORNING-PROOF ' "$log")" -eq 1 ]
  else
    grep -Fx 'MORNING-PROOF-OFFLINE no warning' "$log"
    if grep -q '^MORNING-PROOF ' "$log"; then
      echo 'FAIL: offline refresh printed a warning' >&2
      exit 1
    fi
  fi
  if grep -q 'FACTORY-BLOCKER' "$log"; then
    echo 'FAIL: recording proof must not require notification permission' >&2
    exit 1
  fi
  echo "PASS: $mode unreadable morning proof"
done

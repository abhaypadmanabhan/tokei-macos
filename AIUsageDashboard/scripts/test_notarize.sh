#!/usr/bin/env bash
# Run with Bash 3.2 or later. Only a fake tool and clock are used.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${1:-$SCRIPT_DIR/notarize.sh}"
# Bash stops advancing SECONDS automatically once it has been unset.
unset SECONDS

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
PROFILE='fixture-profile'
artifact="$scratch/Tokei test.zip"
id_a=11111111-1111-1111-1111-111111111111
id_b=22222222-2222-2222-2222-222222222222

fake_notarytool() {
  local action="$1" subject="$2" key="$1 $2" row response result expected time
  if [[ $action == submit && $subject == "$artifact" ]]; then key='submit -'; fi
  if [[ $# != 4 || $3 != --keychain-profile || $4 != "$PROFILE" ]]; then
    printf 'Wrong arguments for %s\n' "$key" >>"$scratch/errors"
    return 99
  fi

  read -r row <"$scratch/next"
  if ! read -r expected subject time result response < <(awk -v row="$row" 'NR == row { print; exit }' "$scratch/steps"); then
    printf 'Unexpected %s at %ss\n' "$key" "$SECONDS" >>"$scratch/errors"
    return 99
  fi
  if [[ $key != "$expected $subject" || $SECONDS != "$time" ]]; then
    printf 'Expected %s %s at %ss, got %s at %ss\n' \
      "$expected" "$subject" "$time" "$key" "$SECONDS" >>"$scratch/errors"
    return 99
  fi
  printf '%s\n' "$((row + 1))" >"$scratch/next"

  case "$action" in
    submit) if [[ -n $response ]]; then printf 'Successfully uploaded file.\n  id: %s\n' "$response"; fi ;;
    info)   if [[ -n $response ]]; then printf '  status: %s\n' "$response"; fi ;;
    log)    printf 'Synthetic diagnostic\n' ;;
  esac
  return "$result"
}

# Also intercept the old implementation's command when reproducing the bug.
xcrun() {
  [[ $1 == notarytool ]] || return 99
  shift
  fake_notarytool "$@"
}

sleep() {
  SECONDS=$((SECONDS + $1))
}

failures=0
run_case() {
  local name="$1" want="$2" log_text="$3" tool="${4-fake_notarytool}" result next steps
  local SECONDS=0
  cat >"$scratch/steps"
  steps="$(awk 'END { print NR }' "$scratch/steps")"
  printf '1\n' >"$scratch/next"
  : >"$scratch/errors"

  # Give the function the same errexit behavior as a top-level release call.
  set +e
  (set -e; notarize "$artifact" app "$tool") >"$scratch/output" 2>&1
  result=$?
  set -e
  read -r next <"$scratch/next"

  if [[ $result == "$want" && $next == "$((steps + 1))" && ! -s $scratch/errors ]] \
    && grep -Fq -- "$log_text" "$scratch/output"; then
    printf 'PASS %s\n' "$name"
  else
    printf 'FAIL %s (exit %s, expected %s, consumed %s/%s tool calls)\n' \
      "$name" "$result" "$want" "$((next - 1))" "$steps" >&2
    head -n 2 "$scratch/errors" >&2
    tail -n 6 "$scratch/output" >&2
    failures=$((failures + 1))
  fi
}

run_case 'accepts a normal submission through xcrun' 0 Accepted '' <<EOF
submit - 0 0 $id_a
info $id_a 0 0 Accepted
EOF

run_case 'polls a complete ID printed before a submit crash' 0 'exit 138' <<EOF
submit - 0 138 $id_a
info $id_a 0 0 Accepted
EOF

run_case 'retries a missing ID' 0 'resubmitting' <<EOF
submit - 0 138
submit - 0 0 $id_b
info $id_b 0 0 Accepted
EOF

for elapsed in $(seq 0 20 260); do printf 'info %s %s 138\n' "$id_a" "$elapsed"; done >"$scratch/crashes"
run_case 'polls through fourteen crashes and a blank reply' 0 Accepted <<EOF
submit - 0 0 $id_a
$(cat "$scratch/crashes")
info $id_a 280 0
info $id_a 300 0 Accepted
EOF

for elapsed in $(seq 0 20 300); do printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed"; done >"$scratch/wedge"
run_case 'resubmits at five minutes and accepts the new ID' 0 'resubmitting' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 300 0 $id_b
info $id_a 300 0 In Progress
info $id_b 300 0 Accepted
EOF

run_case 'keeps polling the first ID after resubmitting' 0 "$id_a: Accepted" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 300 0 $id_b
info $id_a 300 0 In Progress
info $id_b 300 0 In Progress
info $id_a 320 0 Accepted
EOF

run_case 'stops on Invalid and fetches diagnostics' 1 'Synthetic diagnostic' <<EOF
submit - 0 0 $id_a
info $id_a 0 0 Invalid
log $id_a 0 0
EOF

run_case 'stops if an older ID is rejected after a retry' 1 'Synthetic diagnostic' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 300 0 $id_b
info $id_a 300 0 In Progress
info $id_b 300 0 In Progress
info $id_a 320 0 Rejected
log $id_a 320 0
EOF

run_case 'stops after one retry if both IDs are unusable' 1 '2 attempts' <<EOF
submit - 0 138
submit - 0 0 ${id_b%?}
EOF

for elapsed in $(seq 320 20 580); do printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed"; done >"$scratch/slow"
run_case 'keeps polling after a missing ID already used the retry' 0 Accepted <<EOF
submit - 0 138
submit - 0 0 $id_a
$(cat "$scratch/wedge" "$scratch/slow")
info $id_a 600 0 Accepted
EOF

for elapsed in $(seq 300 20 2400); do
  printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed" "$id_b" "$elapsed"
done >"$scratch/wedge-two"
run_case 'stops at the deadline with two uploads and reports both IDs' 1 "$id_a $id_b" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 300 0 $id_b
$(cat "$scratch/wedge-two")
EOF

[[ $failures == 0 ]]

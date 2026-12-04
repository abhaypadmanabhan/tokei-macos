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
printf 'Synthetic release archive\n' >"$artifact"
id_a=11111111-1111-1111-1111-111111111111
id_b=22222222-2222-2222-2222-222222222222
id_other=33333333-3333-3333-3333-333333333333
id_c=44444444-4444-4444-4444-444444444444

history_entry() {
  printf '  --------------------------------------------------\n    createdDate: %s\n    id: %s\n    name: %s\n    status: Accepted\n' "$1" "$2" "$3"
}

fake_notarytool() {
  local action="$1" subject key row response result expected time upload_name
  shift
  if [[ $action == history ]]; then subject=-; else subject="$1"; shift; fi
  key="$action $subject"
  if [[ $action == submit && $subject -ef $artifact ]]; then key='submit -'; fi
  if [[ $# != 2 || $1 != --keychain-profile || $2 != "$PROFILE" ]]; then
    printf 'Wrong arguments for %s\n' "$key" >>"$scratch/errors"
    return 99
  fi

  read -r row <"$scratch/next"
  read -r expected subject time result response < <(awk -v row="$row" 'NR == row { print; exit }' "$scratch/steps") || expected=
  if [[ $action == history && $expected != history ]]; then
    printf 'Successfully received submission history.\n  history\n'
    return 0
  fi
  if [[ -z $expected ]]; then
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
    history)
      local -a links=("$scratch"/.notary.*/*-"${artifact##*/}")
      if [[ ${#links[@]} != 1 || ! ${links[0]} -ef $artifact ]]; then
        printf 'Expected one unique upload name for history lookup\n' >>"$scratch/errors"
        return 99
      fi
      upload_name="${links[0]##*/}"
      printf 'Successfully received submission history.\n  history\n'
      history_entry 2026-12-02T20:03:00.000Z "$id_other" "prefix-$upload_name"
      if [[ $response != empty ]]; then
        history_entry 2026-12-02T20:01:00.000Z "$id_a" "$upload_name"
      fi
      if [[ $response == new ]]; then
        history_entry 2026-12-02T20:02:00.000Z "$id_b" "$upload_name"
      fi
      ;;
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
    && ! compgen -G "$scratch/.notary.*" >/dev/null \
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

run_case 'recovers the newest exact basename match after history catches up' 0 "recovered submission $id_b" <<EOF
history - 0 0 old
submit - 0 138
history - 0 0 old
history - 5 0 new
info $id_b 5 0 Accepted
EOF

run_case 'stops after three submit crashes with only a stale history match' 1 'no accepted submission after 3 attempts' <<EOF
history - 0 0 old
submit - 0 138
history - 0 0 old
history - 5 0 old
history - 10 0 old
history - 10 0 old
submit - 10 138
history - 10 0 old
history - 15 0 old
history - 20 0 old
history - 20 0 old
submit - 20 138
history - 20 0 old
history - 25 0 old
history - 30 0 old
EOF

run_case 'resubmits after a crash when the before snapshot fails' 0 'history snapshot is unavailable' <<EOF
history - 0 138 old
submit - 0 138
submit - 0 0 $id_b
info $id_b 0 0 Accepted
EOF

run_case 'resubmits after a crash when history has no new ID' 0 'resubmitting after submit failed without a recoverable ID' <<EOF
history - 0 0 old
submit - 0 138
history - 0 0 old
history - 5 0 old
history - 10 0 old
submit - 10 0 $id_b
info $id_b 10 0 Accepted
EOF

for elapsed in $(seq 0 20 260); do printf 'info %s %s 138\n' "$id_a" "$elapsed"; done >"$scratch/crashes"
run_case 'polls through fourteen crashes and a blank reply' 0 Accepted <<EOF
submit - 0 0 $id_a
$(cat "$scratch/crashes")
info $id_a 280 0
info $id_a 300 0 Accepted
EOF

for elapsed in $(seq 0 20 2700); do printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed"; done >"$scratch/wedge"
run_case 'resubmits at 45 minutes and accepts the new ID' 0 'still In Progress after 2700 seconds' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 2700 0 $id_b
info $id_a 2700 0 In Progress
info $id_b 2700 0 Accepted
EOF

run_case 'keeps polling the first ID after resubmitting' 0 "$id_a: Accepted" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 2700 0 $id_b
info $id_a 2700 0 In Progress
info $id_b 2700 0 In Progress
info $id_a 2720 0 Accepted
EOF

run_case 'stops on Invalid and fetches diagnostics' 1 'Synthetic diagnostic' <<EOF
submit - 0 0 $id_a
info $id_a 0 0 Invalid
log $id_a 0 0
EOF

run_case 'stops if an older ID is rejected after a retry' 1 'Synthetic diagnostic' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 2700 0 $id_b
info $id_a 2700 0 In Progress
info $id_b 2700 0 In Progress
info $id_a 2720 0 Rejected
log $id_a 2720 0
EOF

run_case 'fails a partial ID from a successful submit without a history match' 1 'no new matching submission' <<EOF
history - 0 0 old
submit - 0 0 ${id_a%?}
history - 0 0 old
history - 5 0 old
history - 10 0 old
EOF

run_case 'recovers a missing ID on a wedged submission retry' 0 "recovered submission $id_b" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
history - 2700 0 old
submit - 2700 138
history - 2700 0 new
info $id_a 2700 0 In Progress
info $id_b 2700 0 Accepted
EOF

run_case 'keeps polling the first ID if a failed retry only reveals the first upload' 0 "$id_a: Accepted" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
history - 2700 0 empty
submit - 2700 138
history - 2700 0 old
history - 2705 0 old
history - 2710 0 old
info $id_a 2710 0 Accepted
EOF

for elapsed in $(seq 0 20 2680); do printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed"; done >"$scratch/before-crashes"
run_case 'waits for a known in-progress status after repeated info crashes' 0 'resubmitting' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/before-crashes")
info $id_a 2700 138
info $id_a 2720 138
info $id_a 2740 138
info $id_a 2760 0 In Progress
submit - 2760 0 $id_b
info $id_a 2760 0 In Progress
info $id_b 2760 0 Accepted
EOF

run_case 'still accepts a complete submit ID if history is unavailable' 0 Accepted <<EOF
history - 0 138 old
submit - 0 138 $id_a
info $id_a 0 0 Accepted
EOF

run_case 'tolerates a crashed history lookup during recovery' 0 "recovered submission $id_b" <<EOF
history - 0 0 old
submit - 0 138
history - 0 138 new
history - 5 0 new
info $id_b 5 0 Accepted
EOF

run_case 'ignores a status printed by a failed info call' 0 "$id_a: Accepted" <<EOF
submit - 0 0 $id_a
info $id_a 0 138 Invalid
info $id_a 20 0 Accepted
EOF

for elapsed in $(seq 2700 20 5400); do
  printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed" "$id_b" "$elapsed"
done >"$scratch/wedge-two"
for elapsed in $(seq 5400 20 8100); do
  printf 'info %s %s 0 In Progress\n' "$id_a" "$elapsed" "$id_b" "$elapsed" "$id_c" "$elapsed"
done >"$scratch/wedge-three"
run_case 'stops after two resubmissions and reports all three IDs' 1 "$id_a $id_b $id_c" <<EOF
submit - 0 0 $id_a
$(cat "$scratch/wedge")
submit - 2700 0 $id_b
$(cat "$scratch/wedge-two")
submit - 5400 0 $id_c
$(cat "$scratch/wedge-three")
EOF

for elapsed in $(seq 2700 20 3000); do printf 'info %s %s 0\n' "$id_a" "$elapsed"; done >"$scratch/blank-status"
run_case 'stops after the status grace period without blindly resubmitting' 1 'status unavailable' <<EOF
submit - 0 0 $id_a
$(cat "$scratch/before-crashes")
$(cat "$scratch/blank-status")
EOF

[[ $failures == 0 ]]

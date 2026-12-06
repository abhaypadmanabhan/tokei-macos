#!/usr/bin/env bash

# Print the newest submission ID for this exact upload name, if one exists.
notarize_history_id() {
  local upload_name="$1" history
  history="$(xcrun notarytool history --keychain-profile "$PROFILE")" || return 1
  NOTARY_UPLOAD_NAME="$upload_name" awk '
    function remember() {
      if (name == ENVIRON["NOTARY_UPLOAD_NAME"] && id != "" && date > newest) {
        newest = date
        newest_id = id
      }
    }
    $1 == "createdDate:" { remember(); date = $2; name = id = "" }
    $1 == "id:" { id = $2 }
    $1 == "name:" { sub(/^[[:space:]]*name: /, ""); name = $0 }
    END { remember(); if (newest_id != "") print newest_id }
  ' <<<"$history"
}

# Run directly or source from the release script.
# In 0.7.1, submit --wait hit SIGBUS mid-poll after the upload landed. Poll info
# separately. Piping submit into grep -m1 also caused exit 141 (SIGPIPE) when
# grep stopped reading after the ID, so capture the whole response before parsing.
notarize() (
  local target="$1" prefix="notarize($2)"

  # Give the same bytes a unique upload name so history cannot match a parallel
  # release of the same version on the shared team. Keep the original extension.
  local upload_dir upload_target
  upload_dir="$(mktemp -d "$(dirname "$target")/.notary.XXXXXXXX")" || return 1
  upload_target="$upload_dir/${upload_dir##*.}-${target##*/}"
  trap 'rm -f -- "$upload_target"; rmdir -- "$upload_dir"' EXIT
  ln -- "$target" "$upload_target" || return 1

  # Keep all known IDs in the positional parameters so an earlier upload can still finish.
  set --
  local -r uuid='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
  local -r max_attempts=3 retry_seconds=$((45 * 60)) status_grace_seconds=$((5 * 60)) poll_seconds=20
  local attempt out id status previous_id recovered_id history_available delay submit_rc retry_crash
  local retry_at deadline attempt_id attempt_status

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    history_available=1
    previous_id="$(notarize_history_id "${upload_target##*/}")" || history_available=0
    # Capture all stdout even when the tool crashes, without cutting its pipe short.
    submit_rc=0
    out="$(xcrun notarytool submit "$upload_target" --no-wait --keychain-profile "$PROFILE")" || submit_rc=$?
    if (( submit_rc != 0 )); then
      printf '%s: submit exited non-zero (exit %s)\n' "$prefix" "$submit_rc" >&2
    fi
    id="$(awk '$1 == "id:" && !seen { print $2; seen = 1 }' <<<"$out")"

    if [[ ! $id =~ $uuid ]] && (( history_available )); then
      for delay in 0 5 5; do
        if (( delay > 0 )); then sleep "$delay"; fi
        recovered_id="$(notarize_history_id "${upload_target##*/}")" || continue
        if [[ $recovered_id =~ $uuid && $recovered_id != "$previous_id" && " $* " != *" $recovered_id "* ]]; then
          id="$recovered_id"
          printf '%s: recovered submission %s from history\n' "$prefix" "$id"
          break
        fi
      done
    fi

    retry_at=$((SECONDS + retry_seconds))
    deadline=$((retry_at + status_grace_seconds))
    retry_crash=0
    attempt_id=

    if [[ $id =~ $uuid ]]; then
      printf '%s: submission %s (attempt %s of %s)\n' "$prefix" "$id" "$attempt" "$max_attempts"
      set -- "$@" "$id"
      attempt_id="$id"
    else
      if (( history_available )); then
        printf '%s: submit produced no complete ID and history has no new matching submission\n' "$prefix" >&2
      else
        printf '%s: submit produced no complete ID and the pre-submit history snapshot is unavailable\n' "$prefix" >&2
      fi
      retry_crash=$submit_rc
    fi

    while :; do
      attempt_status=
      for id in "$@"; do
        out="$(xcrun notarytool info "$id" --keychain-profile "$PROFILE")" || {
          printf '%s: info for %s exited non-zero (exit %s)\n' "$prefix" "$id" "$?" >&2
          out=""
        }
        status="$(awk '/^[[:space:]]*status:/ && !seen {
          sub(/^[[:space:]]*status:[[:space:]]*/, "")
          sub(/[[:space:]]*$/, "")
          print; seen = 1
        }' <<<"$out")"
        if [[ $id == "$attempt_id" ]]; then attempt_status="$status"; fi
        printf '%s: %s: %s\n' "$prefix" "$id" "${status:-status unavailable}"
        case "$status" in
          Accepted) return 0 ;;
          Invalid|Rejected)
            xcrun notarytool log "$id" --keychain-profile "$PROFILE" || true
            return 1 ;;
        esac
      done

      if (( retry_crash && attempt < max_attempts )); then
        printf '%s: resubmitting after submit failed without a recoverable ID\n' "$prefix" >&2
        continue 2
      fi
      if (( SECONDS >= retry_at )) && [[ $attempt_status == 'In Progress' ]]; then
        if (( attempt == max_attempts )); then break 2; fi
        printf '%s: submission %s still In Progress after %s seconds, resubmitting\n' \
          "$prefix" "$attempt_id" "$retry_seconds" >&2
        continue 2
      fi
      if (( $# == 0 || SECONDS >= deadline )); then break 2; fi
      sleep "$poll_seconds"
    done
  done

  printf '%s: no accepted submission after %s attempts. Submission IDs: %s\n' \
    "$prefix" "$attempt" "${*:-none}" >&2
  return 1
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -euo pipefail
  if [[ $# != 2 || -z $1 || -z $2 ]]; then
    printf 'Usage: %s <artifact-path> <label>\n' "$0" >&2
    exit 2
  fi
  PROFILE="${TOKEI_NOTARY_PROFILE:-voxi-notary}"
  notarize "$1" "$2"
fi

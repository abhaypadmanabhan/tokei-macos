#!/usr/bin/env bash

# Print the newest submission ID for this exact upload name, if one exists.
notarize_history_id() {
  local upload_name="$1" history
  shift
  history="$("$@" history --keychain-profile "$PROFILE")" || return 1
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

# Source from the release script. The optional third argument selects a test tool.
# In 0.7.1, submit --wait hit SIGBUS mid-poll after the upload landed. Poll info
# separately. Piping submit into grep -m1 also caused exit 141 (SIGPIPE) when
# grep stopped reading after the ID, so capture the whole response before parsing.
notarize() (
  local target="$1" prefix="notarize($2)"
  local -a tool=(xcrun notarytool)
  if [[ -n ${3:-} ]]; then tool=("$3"); fi

  # Give the same bytes a unique upload name so history cannot match a parallel
  # release of the same version on the shared team. Keep the original extension.
  local upload_dir upload_target
  upload_dir="$(mktemp -d "$(dirname "$target")/.notary.XXXXXXXX")" || return 1
  upload_target="$upload_dir/${upload_dir##*.}-${target##*/}"
  trap 'rm -f -- "$upload_target"; rmdir -- "$upload_dir"' EXIT
  ln -- "$target" "$upload_target" || return 1

  # Keep the IDs from both attempts in the positional parameters.
  set --
  local -r uuid='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
  local -r max_attempts=2 retry_seconds=300 timeout_seconds=2400 poll_seconds=20
  local attempt out id status retry_at deadline previous_id recovered_id history_available delay

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    history_available=1
    previous_id="$(notarize_history_id "${upload_target##*/}" "${tool[@]}")" || history_available=0
    # Capture all stdout even when the tool crashes, without cutting its pipe short.
    out="$("${tool[@]}" submit "$upload_target" --keychain-profile "$PROFILE")" \
      || printf '%s: submit exited non-zero (exit %s)\n' "$prefix" "$?" >&2
    id="$(awk '$1 == "id:" && !seen { print $2; seen = 1 }' <<<"$out")"

    if [[ ! $id =~ $uuid ]] && (( history_available )); then
      for delay in 0 5 5; do
        if (( delay > 0 )); then sleep "$delay"; fi
        recovered_id="$(notarize_history_id "${upload_target##*/}" "${tool[@]}")" || continue
        if [[ $recovered_id =~ $uuid && $recovered_id != "$previous_id" && $recovered_id != "${1:-}" ]]; then
          id="$recovered_id"
          printf '%s: recovered submission %s from history\n' "$prefix" "$id"
          break
        fi
      done
    fi

    if (( attempt == 1 )); then deadline=$((SECONDS + timeout_seconds)); fi
    retry_at=$((SECONDS + retry_seconds))

    if [[ $id =~ $uuid ]]; then
      printf '%s: submission %s (attempt %s of %s)\n' "$prefix" "$id" "$attempt" "$max_attempts"
      set -- "$@" "$id"
    else
      if (( history_available )); then
        printf '%s: submit produced no complete ID and history has no new matching submission\n' "$prefix" >&2
      else
        printf '%s: submit produced no complete ID and the pre-submit history snapshot is unavailable\n' "$prefix" >&2
      fi
      if (( $# == 0 )); then break; fi
    fi

    while :; do
      for id in "$@"; do
        out="$("${tool[@]}" info "$id" --keychain-profile "$PROFILE")" || {
          printf '%s: info for %s exited non-zero (exit %s)\n' "$prefix" "$id" "$?" >&2
          out=""
        }
        status="$(awk '/^[[:space:]]*status:/ && !seen {
          sub(/^[[:space:]]*status:[[:space:]]*/, "")
          sub(/[[:space:]]*$/, "")
          print; seen = 1
        }' <<<"$out")"
        printf '%s: %s: %s\n' "$prefix" "$id" "${status:-status unavailable}"
        case "$status" in
          Accepted) return 0 ;;
          Invalid|Rejected)
            "${tool[@]}" log "$id" --keychain-profile "$PROFILE" || true
            return 1 ;;
        esac
      done

      if (( SECONDS >= deadline )); then break; fi
      if (( attempt < max_attempts && SECONDS >= retry_at )) && [[ $status == 'In Progress' ]]; then
        printf '%s: submission %s still In Progress after %s seconds, resubmitting once\n' \
          "$prefix" "$id" "$retry_seconds" >&2
        break
      fi
      sleep "$poll_seconds"
    done

    if (( attempt == max_attempts || SECONDS >= deadline )); then break; fi
  done

  printf '%s: no accepted submission after %s attempts. Submission IDs: %s\n' \
    "$prefix" "$attempt" "${*:-none}" >&2
  return 1
)

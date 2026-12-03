#!/usr/bin/env bash
# Source from the release script. The optional third argument selects a test tool.
notarize() {
  local target="$1" prefix="notarize($2)"
  local -a tool=(xcrun notarytool)
  if [[ -n ${3:-} ]]; then tool=("$3"); fi

  # Keep the IDs returned by these uploads in the positional parameters.
  # A shared profile's history cannot reliably identify an upload with no ID.
  set --
  local -r uuid='^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$'
  local -r max_attempts=2 retry_seconds=300 timeout_seconds=2400 poll_seconds=20
  local attempt out id status retry_at deadline reason

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    if (( attempt > 1 )); then
      printf '%s: %s, resubmitting (attempt %s of %s)\n' "$prefix" "$reason" "$attempt" "$max_attempts" >&2
    fi

    # Capture all stdout even when the tool crashes, without cutting its pipe short.
    out="$("${tool[@]}" submit "$target" --keychain-profile "$PROFILE")" \
      || printf '%s: submit exited non-zero (exit %s)\n' "$prefix" "$?" >&2
    id="$(awk '$1 == "id:" && !seen { print $2; seen = 1 }' <<<"$out")"

    if (( attempt == 1 )); then deadline=$((SECONDS + timeout_seconds)); fi
    retry_at=$((SECONDS + retry_seconds))
    if (( attempt == max_attempts )); then retry_at=$deadline; fi

    if [[ $id =~ $uuid ]]; then
      printf '%s: submission %s (attempt %s of %s)\n' "$prefix" "$id" "$attempt" "$max_attempts"
      set -- "$@" "$id"
      reason="submission $id is still unresolved after $retry_seconds seconds"
    else
      reason='submit produced no complete submission ID'
      printf '%s: %s\n' "$prefix" "$reason" >&2
      # Retry promptly. If all uploads are spent, give any earlier IDs a chance.
      if (( attempt < max_attempts || $# == 0 )); then retry_at=$SECONDS; fi
    fi

    while :; do
      for id in "$@"; do
        out="$("${tool[@]}" info "$id" --keychain-profile "$PROFILE")" \
          || printf '%s: info for %s exited non-zero (exit %s)\n' "$prefix" "$id" "$?" >&2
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

      if (( SECONDS >= retry_at || SECONDS >= deadline )); then break; fi
      sleep "$poll_seconds"
    done

    if (( attempt == max_attempts || SECONDS >= deadline )); then break; fi
  done

  printf '%s: no accepted submission after %s attempts. Submission IDs: %s\n' \
    "$prefix" "$attempt" "${*:-none}" >&2
  return 1
}

#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /path/to/Tokei.app\n' "$0" >&2
    exit 2
fi

check_bundle_id() {
    local plist="$1" expected="$2" actual
    if ! actual=$(/usr/bin/plutil -extract CFBundleIdentifier raw -expect string -o - -- "$plist"); then
        printf 'FAIL: Could not read CFBundleIdentifier from %s\n' "$plist" >&2
        return 1
    fi
    if [[ "$actual" != "$expected" ]]; then
        printf 'FAIL: %s has bundle ID %s, expected %s\n' "$plist" "$actual" "$expected" >&2
        return 1
    fi
}

app="$1"
check_bundle_id "$app/Contents/Info.plist" ai.padzy.tokei
check_bundle_id "$app/Contents/Frameworks/AIUsageDashboardCore.framework/Resources/Info.plist" ai.padzy.tokei.core
printf 'PASS: Tokei and its Core framework use the ai.padzy.tokei namespace\n'

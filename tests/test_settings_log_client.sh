#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-settings-log-client-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-settings-log-client-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/Settings" \
    "$repo/tests/test_settings_log_client.m" "$repo/Settings/ODSettingsLogClient.m" \
    -framework Foundation -o "$tmp/test_settings_log_client"
"$tmp/test_settings_log_client"

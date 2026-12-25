#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odsettings-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    -I"$repo/Settings" \
    "$repo/tests/test_settings_state.m" \
    "$repo/Settings/ODSettingsStatus.m" \
    "$repo/Settings/ODSettingsLocalization.m" \
    "$repo/src/shared/ODPreferences.m" \
    "$repo/src/shared/ODStatusSnapshot.m" \
    -framework Foundation -framework CoreFoundation \
    -o "$tmp/test_settings_state"

"$tmp/test_settings_state"

#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odsettings-l10n-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    -I"$repo/Settings" \
    "$repo/tests/test_settings_localization.m" \
    "$repo/Settings/ODSettingsLocalization.m" \
    "$repo/Settings/ODSettingsStatus.m" \
    "$repo/src/shared/ODPreferences.m" \
    "$repo/src/shared/ODStatusSnapshot.m" \
    -framework Foundation -framework CoreFoundation \
    -o "$tmp/test_settings_localization"

ODEBUG_SETTINGS_RESOURCES="$repo/Settings/Resources" \
    "$tmp/test_settings_localization"

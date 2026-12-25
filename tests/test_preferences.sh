#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odprefs-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    "$repo/tests/test_preferences.m" \
    "$repo/src/shared/ODPreferences.m" \
    -framework Foundation \
    -o "$tmp/test_preferences"

"$tmp/test_preferences"

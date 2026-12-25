#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-log-export-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-log-export-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    "$repo/tests/test_log_export.m" "$repo/src/shared/ODLogExport.m" \
    -framework Foundation -o "$tmp/test_log_export"
"$tmp/test_log_export"

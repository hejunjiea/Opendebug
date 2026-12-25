#!/bin/sh
# Pure host tests: intentionally never links ODAXRuntime.m or contacts a device.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-ax-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-ax-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/plugin" -I"$repo/src/shared" \
    "$repo/tests/test_ax_tools.m" \
    "$repo/src/shared/ODResult.m" "$repo/src/shared/ODCapability.m" \
    "$repo/src/shared/ODRouter.m" "$repo/src/shared/ODLog.m" \
    "$repo/src/plugin/ODAXSession.m" "$repo/src/plugin/ODAXTools.m" \
    -framework Foundation -framework CoreFoundation -framework CoreGraphics \
    -o "$tmp/test_ax_tools"
# A watchdog turns any accidental marshal deadlock into a bounded test failure.
"$tmp/test_ax_tools" &
pid=$!
( sleep 15; kill -TERM "$pid" 2>/dev/null || : ) &
watchdog=$!
status=0
wait "$pid" || status=$?
kill "$watchdog" 2>/dev/null || :
wait "$watchdog" 2>/dev/null || :
exit "$status"

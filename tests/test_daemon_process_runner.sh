#!/bin/sh
# Host-only ODDaemonProcessRunner tests: spawns real /bin/sh children on macOS, no device access.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-daemon-proc-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-daemon-proc-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/daemon" -I"$repo/src/shared" \
    "$repo/tests/test_daemon_process_runner.m" "$repo/src/daemon/ODDaemonProcessRunner.m" \
    -framework Foundation -o "$tmp/test_daemon_process_runner"
"$tmp/test_daemon_process_runner"

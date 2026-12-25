#!/bin/sh
# Host-only ODDaemonLogService tests: fake helper scripts, injected runner, temp crash directories.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-daemon-log-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-daemon-log-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/daemon" -I"$repo/src/shared" \
    "$repo/tests/test_daemon_log_service.m" "$repo/src/daemon/ODDaemonLogService.m" "$repo/src/daemon/ODDaemonProcessRunner.m" \
    -framework Foundation -o "$tmp/test_daemon_log_service"
"$tmp/test_daemon_log_service"

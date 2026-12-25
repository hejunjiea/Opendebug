#!/bin/sh
# Host-only ODDaemonFileService tests against a temporary directory, no device access.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-daemon-file-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-daemon-file-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/daemon" -I"$repo/src/shared" \
    "$repo/tests/test_daemon_file_service.m" "$repo/src/daemon/ODDaemonFileService.m" "$repo/src/daemon/ODDaemonProcessRunner.m" \
    -framework Foundation -o "$tmp/test_daemon_file_service"
"$tmp/test_daemon_file_service"

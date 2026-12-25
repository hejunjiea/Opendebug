#!/bin/sh
# Host-only ODDaemonInstallService tests with injected process runner / installers, no device access.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-daemon-install-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-daemon-install-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/daemon" -I"$repo/src/shared" \
    "$repo/tests/test_daemon_install_service.m" "$repo/src/daemon/ODDaemonInstallService.m" "$repo/src/daemon/ODDaemonProcessRunner.m" \
    -framework Foundation -o "$tmp/test_daemon_install_service"
"$tmp/test_daemon_install_service"

#!/bin/sh
# Host-only ODOCRWorkerClient tests: spawns a fake Python worker in a temp dir, no device access.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-ocr-worker-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-ocr-worker-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
cp "$repo/tests/fake_ocr_worker.py" "$tmp/fake_ocr_worker.py"
chmod 755 "$tmp/fake_ocr_worker.py"
mkdir -p "$tmp/resources"
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/plugin" -I"$repo/src/shared" \
    "$repo/tests/test_ocr_worker_client.m" "$repo/src/plugin/ODOCRWorkerClient.m" \
    -framework Foundation -o "$tmp/test_ocr_worker_client"
"$tmp/test_ocr_worker_client" "$tmp/fake_ocr_worker.py" "$tmp/resources"

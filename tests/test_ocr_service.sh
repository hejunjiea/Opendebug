#!/bin/sh
# Host-only OCR orchestration tests: never links platform capture/AX runtime or touches a device.
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-ocr-service-tests.XXXXXX")
cleanup() {
    case "$tmp" in "${TMPDIR:-/tmp}/odebug-ocr-service-tests."*) rm -rf -- "$tmp" ;; esac
}
trap cleanup EXIT HUP INT TERM
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/plugin" -I"$repo/src/shared" \
    "$repo/tests/test_ocr_service.m" \
    "$repo/src/shared/ODResult.m" "$repo/src/shared/ODCapability.m" \
    "$repo/src/shared/ODRouter.m" "$repo/src/shared/ODLog.m" \
    "$repo/src/plugin/ODAXSession.m" "$repo/src/plugin/ODAXTools.m" \
    "$repo/src/plugin/ODOCRService.m" \
    -framework Foundation -framework CoreFoundation -framework CoreGraphics \
    -o "$tmp/test_ocr_service"
"$tmp/test_ocr_service"

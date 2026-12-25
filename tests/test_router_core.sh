#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odrouter-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    "$repo/tests/test_router_core.m" \
    "$repo/src/shared/ODResult.m" \
    "$repo/src/shared/ODCapability.m" \
    "$repo/src/shared/ODLog.m" \
    "$repo/src/shared/ODRouter.m" \
    "$repo/src/shared/ODPath.m" \
    "$repo/src/shared/ODStatusSnapshot.m" \
    -framework Foundation -framework CoreFoundation \
    -o "$tmp/test_router_core"

"$tmp/test_router_core"

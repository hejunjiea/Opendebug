#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odmcp-transfer-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    -I"$repo/src/daemon" \
    "$repo/tests/test_mcp_transfer.m" \
    "$repo/src/daemon/ODMCP.m" \
    "$repo/src/daemon/ODMCPTransfer.m" \
    "$repo/src/shared/ODResult.m" \
    "$repo/src/shared/ODCapability.m" \
    "$repo/src/shared/ODRouter.m" \
    "$repo/src/shared/ODPath.m" \
    "$repo/src/shared/ODLog.m" \
    "$repo/src/shared/ODChannel.m" \
    -framework Foundation -pthread \
    -o "$tmp/test_mcp_transfer"

TMPDIR="$tmp/" "$tmp/test_mcp_transfer"

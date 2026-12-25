#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odchannel-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    "$repo/tests/test_channel_transport.m" \
    "$repo/src/shared/ODResult.m" \
    "$repo/src/shared/ODChannel.m" \
    -framework Foundation \
    -o "$tmp/test_channel_transport"

"$tmp/test_channel_transport"

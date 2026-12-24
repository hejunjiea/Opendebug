#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-vcdump.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
 -I"$repo/tests/support/vcdump" "$repo/tests/test_vc_dump_bounds.m" \
 -framework Foundation -framework CoreGraphics -o "$tmp/test"
"$tmp/test"

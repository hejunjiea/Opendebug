#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-capability-support.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/plugin" \
    "$repo/tests/test_capability_support.m" \
    -framework Foundation -framework CoreFoundation \
    -o "$tmp/test_capability_support"

"$tmp/test_capability_support"

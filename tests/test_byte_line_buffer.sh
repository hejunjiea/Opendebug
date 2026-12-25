#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
ROOT="$PWD"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
    -I"$ROOT/src/shared" \
    "$ROOT/src/shared/ODByteLineBuffer.m" \
    "$ROOT/tests/test_byte_line_buffer.m" \
    -framework Foundation -o "$TMP/test_byte_line_buffer"
"$TMP/test_byte_line_buffer"

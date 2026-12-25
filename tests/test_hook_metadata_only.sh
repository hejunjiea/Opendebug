#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-hook-pure.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
 -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" "$repo/tests/test_hook_metadata_only.m" "$repo/src/plugin/TANReconIndex.m" -framework Foundation -o "$tmp/test"
"$tmp/test"

#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odcapability-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$repo/src/shared" \
    "$repo/tests/test_capability_registry.m" \
    "$repo/src/shared/ODCapability.m" \
    "$repo/src/shared/ODResult.m" \
    -framework Foundation -o "$tmp/test_capability_registry"

"$tmp/test_capability_registry"

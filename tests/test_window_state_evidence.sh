#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-windowstate.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
 -DTAN_WINDOW_FIXTURE_DYLIB -I"$repo/tests/support/windowstate" \
 -dynamiclib -undefined dynamic_lookup "$repo/tests/test_window_state_evidence.m" \
 -framework Foundation -framework CoreGraphics -o "$tmp/TrollOpenJB.dylib"
clang -fobjc-arc -fblocks -Wall -Wextra -Werror -Wno-unused-parameter \
 -I"$repo/tests/support/windowstate" "$repo/tests/test_window_state_evidence.m" \
 -framework Foundation -framework CoreGraphics -o "$tmp/test"
"$tmp/test" "$tmp/TrollOpenJB.dylib"

# Foundation-only namespace链接必须保留公共执行器，不引用UIKit类。
clang -fobjc-arc -fblocks -Wall -Wextra -Werror \
 -DTAN_WINDOW_FOUNDATION_TEST "$repo/tests/test_window_state_evidence.m" \
 -framework Foundation -o "$tmp/foundation"
"$tmp/foundation"

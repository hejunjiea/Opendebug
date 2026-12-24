#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)

grep -Fq 'for candidate in 4321 4322; do' "$repo/odebug.sh"
grep -Fq 'iproxy "$candidate:$candidate" -u "$UDID"' "$repo/odebug.sh"
grep -Fq 'USB 设备 $UDID 已找到，但 4321 和 4322 均无响应' "$repo/odebug.sh"

printf 'USB port fallback source checks passed\n'

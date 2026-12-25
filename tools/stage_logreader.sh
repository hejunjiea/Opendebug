#!/bin/bash
# Stage the unified-log helper (arm64 executable, installed as /usr/bin/odebug-logreader).
# Called from the root Makefile after-stage hook; builds the helper on demand. Offline only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="${1:?usage: stage_logreader.sh <staging-dir>}"
HELPER_DIR="$ROOT/logreader"
# Theos 将签名后的最终产物放在 .theos/obj/<name>；arm64/ 下是未签名、无 entitlements 的中间文件。
HELPER_BIN="$HELPER_DIR/.theos/obj/odebug-logreader"
THEOS="${THEOS:-/opt/theos}"
export THEOS
MAKE_BIN="$(command -v gmake || command -v make)"
if [ -z "$MAKE_BIN" ]; then
    echo "stage_logreader: gmake/make not found" >&2
    exit 1
fi

if [ ! -x "$HELPER_BIN" ]; then
    "$MAKE_BIN" -C "$HELPER_DIR" FINALPACKAGE=1 DEBUG=0 ARCHS=arm64 -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
fi
if [ ! -x "$HELPER_BIN" ]; then
    echo "stage_logreader: helper binary missing after build: $HELPER_BIN" >&2
    exit 1
fi

DEST_BIN="$STAGE/usr/bin"
mkdir -p "$DEST_BIN"
install -m 0755 "$HELPER_BIN" "$DEST_BIN/odebug-logreader"
find "$DEST_BIN" -maxdepth 1 -name .DS_Store -type f -delete 2>/dev/null || true
echo "stage_logreader: staged odebug-logreader into $STAGE"

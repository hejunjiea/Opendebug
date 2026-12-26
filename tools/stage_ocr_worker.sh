#!/bin/bash
# Stage the isolated OCR worker (arm64 executable) and PaddleOCR models into the package.
# Called from the root Makefile after-stage hook; builds the worker on demand. Offline only.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="${1:?usage: stage_ocr_worker.sh <staging-dir>}"
WORKER_DIR="$ROOT/ocr-worker"
# Theos 将签名后的最终产物放在 .theos/obj/<name>；arm64/ 下是未签名、无 entitlements 的中间文件。
WORKER_BIN="$WORKER_DIR/.theos/obj/odebug-ocr-worker"
MODELS="$ROOT/third_party/paddleocr/models"
THEOS="${THEOS:-/opt/theos}"
export THEOS
MAKE_BIN="$(command -v gmake || command -v make)"
if [ -z "$MAKE_BIN" ]; then
    echo "stage_ocr_worker: gmake/make not found" >&2
    exit 1
fi

# Theos passes this plist to its signing helper but does not make the linked tool depend on
# its contents. Re-link and re-sign when the allowlist changes; otherwise an incremental
# build can keep a correctly compiled worker that still carries its old entitlements.
ENTITLEMENTS="$WORKER_DIR/entitlements.plist"
ENTITLEMENTS_STAMP="$WORKER_DIR/.theos/obj/.odebug-ocr-worker-entitlements.sha256"
ENTITLEMENTS_HASH="$(shasum -a 256 "$ENTITLEMENTS" | awk '{print $1}')"
if [ ! -f "$ENTITLEMENTS_STAMP" ] || [ "$(cat "$ENTITLEMENTS_STAMP")" != "$ENTITLEMENTS_HASH" ]; then
    WORKER_NAME="${WORKER_BIN##*/}"
    rm -f "$WORKER_DIR/.theos/obj/arm64/$WORKER_NAME" "$WORKER_BIN"
    mkdir -p "$(dirname "$ENTITLEMENTS_STAMP")"
    printf '%s\n' "$ENTITLEMENTS_HASH" > "$ENTITLEMENTS_STAMP"
fi

# Always ask Theos to build the arm64 worker. Its incremental dependency tracking rebuilds
# modified Vision/Paddle sources while leaving an up-to-date binary alone; checking only
# whether the executable exists would package a stale worker after a source edit.
# The root Theos build exports its own project directory. Override it for this child build,
# otherwise objects are written to the root .theos while WORKER_BIN remains stale.
env THEOS_PROJECT_DIR="$WORKER_DIR" THEOS_STAGING_DIR="$WORKER_DIR/.theos/_" \
    "$MAKE_BIN" -C "$WORKER_DIR" THEOS_PROJECT_DIR="$WORKER_DIR" \
    FINALPACKAGE=1 DEBUG=0 ARCHS=arm64 -j"$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
if [ ! -x "$WORKER_BIN" ]; then
    echo "stage_ocr_worker: worker binary missing after build: $WORKER_BIN" >&2
    exit 1
fi
for name in det.onnx rec.onnx dictionary.json sha256.json; do
    if [ ! -f "$MODELS/$name" ]; then
        echo "stage_ocr_worker: missing PaddleOCR resource: $MODELS/$name" >&2
        exit 1
    fi
done

DEST_BIN="$STAGE/usr/libexec"
DEST_RES="$STAGE/usr/share/opendebug/paddleocr"
mkdir -p "$DEST_BIN" "$DEST_RES"
install -m 0755 "$WORKER_BIN" "$DEST_BIN/odebug-ocr-worker"
for name in det.onnx rec.onnx dictionary.json sha256.json; do
    install -m 0644 "$MODELS/$name" "$DEST_RES/$name"
done
for license in LICENSE-PaddleOCR LICENSE-ONNXRuntime ONNXRuntime-ThirdPartyNotices.txt; do
    if [ -f "$ROOT/third_party/paddleocr/$license" ]; then
        install -m 0644 "$ROOT/third_party/paddleocr/$license" "$DEST_RES/$license"
    fi
done
find "$DEST_BIN" "$DEST_RES" -name .DS_Store -type f -delete 2>/dev/null || true
echo "stage_ocr_worker: staged odebug-ocr-worker + PaddleOCR models into $STAGE"

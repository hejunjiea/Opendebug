#!/bin/bash
# 只做离线测试、编译与打包，不连接、不安装、不重启任何设备。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

export THEOS="${THEOS:-/opt/theos}"
if [ ! -f "$THEOS/makefiles/common.mk" ]; then
    echo "找不到 Theos：$THEOS/makefiles/common.mk（可用 export THEOS=... 指定）" >&2
    exit 1
fi
MAKE_BIN="$(command -v gmake || command -v make)"
if [ -z "$MAKE_BIN" ]; then
    echo "找不到 gmake/make" >&2
    exit 1
fi
CPUS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

if [ "${SKIP_TESTS:-0}" != "1" ]; then
    "$ROOT/test.sh"
fi

find . -path ./.git -prune -o -name .DS_Store -type f -delete 2>/dev/null || true

# 编译 + 打包；THEOS_DEVICE_IP 不在此设置，install.sh 才负责显式安装。
"$MAKE_BIN" package FINALPACKAGE="${FINALPACKAGE:-1}" DEBUG="${DEBUG:-0}" -j"$CPUS" "$@"

DEB_FILE="$(ls -t packages/*.deb 2>/dev/null | head -1 || true)"
if [ -z "$DEB_FILE" ]; then
    echo "编译命令返回成功，但 packages/ 下没有 deb 产物" >&2
    exit 1
fi
if dpkg-deb -c "$DEB_FILE" | awk '/\.DS_Store/{found=1} END{exit found ? 0 : 1}'; then
    echo "产物包含 .DS_Store，拒绝交付：$DEB_FILE" >&2
    exit 1
fi
echo "离线构建完成：$ROOT/$DEB_FILE"
echo "未安装到任何设备；需要时显式执行 ./install.sh <设备IP或主机名>"

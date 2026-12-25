#!/bin/bash
# 显式安装脚本：必须给出设备地址，不读取硬编码 IP，不自动重启 SpringBoard。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

if [ "$#" -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    echo "用法: ./install.sh <设备IP或主机名> [其他 make 参数]"
    echo "示例: ./install.sh 172.20.10.1"
    echo "本脚本只发送安装，不自动重启 SpringBoard；脚本不会连接未指定的设备。"
    exit 2
fi

TARGET_HOST="$1"
shift
if [ -z "$TARGET_HOST" ]; then
    echo "设备地址为空" >&2
    exit 2
fi

export THEOS="${THEOS:-/opt/theos}"
MAKE_BIN="$(command -v gmake || command -v make)"
if [ -z "$MAKE_BIN" ]; then
    echo "找不到 gmake/make" >&2
    exit 1
fi

if ! ls packages/*.deb >/dev/null 2>&1; then
    echo "没有现有 deb 产物，先离线构建（不安装）"
    "$ROOT/build.sh"
fi

THEOS_DEVICE_IP="$TARGET_HOST" "$MAKE_BIN" install FINALPACKAGE=1 "$@"
echo "安装命令已发送到 $TARGET_HOST；未自动重启 SpringBoard。"

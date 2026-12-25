#!/bin/bash
# 离线测试入口：只读/编译本机测试程序，不连接、不操作手机。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

echo "== Python 离线测试 =="
python3 -m unittest discover -s tests -p 'test_*.py' -v

echo "== 主机编译与脚本离线测试 =="
for test_script in tests/test_*.sh; do
    echo "-- $test_script"
    bash "$test_script"
done

echo "离线测试全部通过"

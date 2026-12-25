#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-layout-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
    "$repo/src/daemon/ODLayoutRescue.m" "$repo/tests/test_layout_rescue.m" \
    -framework Foundation -o "$tmp/test_layout_rescue"
"$tmp/test_layout_rescue"

grep -Fq 'odebugd_FILES = $(wildcard src/shared/*.m) $(wildcard src/daemon/*.m)' "$repo/Makefile"
grep -Fq 'moveItemAtPath:source toPath:backup' "$repo/src/daemon/ODLayoutRescue.m"
! grep -Fq 'removeItemAtPath:source' "$repo/src/daemon/ODLayoutRescue.m"
grep -Fq '"RecentAppLayouts.pb.lzfse"' "$repo/src/daemon/ODLayoutRescue.m"
! grep -Fq '"IconState.plist"' "$repo/src/daemon/ODLayoutRescue.m"
grep -Fq 'argv[] = {launchctl.UTF8String, "reboot", "userspace", NULL}' "$repo/src/daemon"/*.m
grep -Fq 'ODLayoutClean(directories, names, layoutCacheTimestamp(), spawnUserspaceReboot)' "$repo/src/daemon"/*.m
grep -Fq 'kern.bootsessionuuid' "$repo/src/daemon"/*.m
grep -Fq 'BootSessionID(清理前)' "$repo/src/daemon"/*.m
grep -Fq 'row z "!layout status|clean"' "$repo/odebug.sh"
grep -Fq '确认可逆备份布局缓存并重启用户空间' "$repo/odebug.sh"
! grep -Eq '"(reboot|shutdown)"[[:space:]]*[,}]' "$repo/src/daemon/ODLayoutRescue.m"

printf 'layout rescue source checks passed\n'

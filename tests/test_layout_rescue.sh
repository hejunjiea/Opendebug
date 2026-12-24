#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-layout-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src" "$repo/src/ODLayoutRescue.m" "$repo/tests/test_layout_rescue.m" \
    -framework Foundation -o "$tmp/test_layout_rescue"
"$tmp/test_layout_rescue"

grep -Fq 'odebugd_FILES = src/odebugd.m src/ODLayoutRescue.m' "$repo/Makefile"
grep -Fq 'moveItemAtPath:source toPath:backup' "$repo/src/ODLayoutRescue.m"
! grep -Fq 'removeItemAtPath:source' "$repo/src/ODLayoutRescue.m"
grep -Fq '"RecentAppLayouts.pb.lzfse"' "$repo/src/ODLayoutRescue.m"
! grep -Fq '"IconState.plist"' "$repo/src/ODLayoutRescue.m"
grep -Fq 'argv[] = {launchctl.UTF8String, "reboot", "userspace", NULL}' "$repo/src/odebugd.m"
grep -Fq 'ODLayoutClean(directories, names, layoutCacheTimestamp(), spawnUserspaceReboot)' "$repo/src/odebugd.m"
grep -Fq 'kern.bootsessionuuid' "$repo/src/odebugd.m"
grep -Fq 'BootSessionID(清理前)' "$repo/src/odebugd.m"
grep -Fq 'row z "!layout status|clean"' "$repo/odebug.sh"
grep -Fq '确认可逆备份布局缓存并重启用户空间' "$repo/odebug.sh"
! grep -Eq '"(reboot|shutdown)"[[:space:]]*[,}]' "$repo/src/ODLayoutRescue.m"

printf 'layout rescue source checks passed\n'

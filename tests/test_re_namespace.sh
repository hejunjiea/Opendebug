#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-re-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
    "$repo/src/plugin/TANReverseEvidence.m" "$repo/src/plugin/TANSettingsImageEvidence.m" "$repo/src/plugin/TANWindowStateEvidence.m" "$repo/src/plugin/TANFunctionTrace.m" \
    "$repo/tests/test_re_namespace.m" \
    -framework Foundation -Wl,-undefined,dynamic_lookup \
    -o "$tmp/test_re_namespace"
"$tmp/test_re_namespace" "$tmp/evidence"

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" -c "$repo/src/plugin/TANReverseEvidence.m" \
    -o "$tmp/TANReverseEvidence.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" -c "$repo/src/plugin/TANFunctionTrace.m" \
    -o "$tmp/TANFunctionTrace.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" -c "$repo/src/plugin/TANHookConsole.m" \
    -o "$tmp/TANHookConsole.o"
shared_objs=""
for src in "$repo"/src/shared/*.m; do
    obj="$tmp/$(basename "$src" .m).o"
    clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
        -I"$repo/tests/support/macos" -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
        -c "$src" -o "$obj"
    shared_objs="$shared_objs $obj"
done
console_objs=""
for src in "$repo/src/plugin/TANDebugConsole.m" "$repo"/src/plugin/ODConsole*.m; do
    obj="$tmp/$(basename "$src" .m).o"
    clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
        -I"$repo/tests/support/macos" -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
        -c "$src" -o "$obj"
    console_objs="$console_objs $obj"
done
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
    -I"$repo/tests/support/macos" -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
    -c "$repo/src/plugin/ODPluginRPC.m" -o "$tmp/ODPluginRPC.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/tests/support/macos" -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
    -c "$repo/tests/test_hook_evidence_output.m" \
    -o "$tmp/test_hook_evidence_output.o"
clang "$repo/src/plugin/TANSettingsImageEvidence.m" "$repo/src/plugin/TANWindowStateEvidence.m" -fobjc-arc "$tmp/TANReverseEvidence.o" "$tmp/TANFunctionTrace.o" "$tmp/TANHookConsole.o" \
    $shared_objs $console_objs "$tmp/ODPluginRPC.o" "$tmp/test_hook_evidence_output.o" \
    -framework Foundation -framework CoreGraphics \
    -Wl,-undefined,dynamic_lookup \
    -o "$tmp/test_hook_evidence_output"
"$tmp/test_hook_evidence_output" "$tmp/hook-evidence"

grep -Fq '$(wildcard src/plugin/*.m)' "$repo/Makefile"
grep -Fq '#import "TANReverseEvidence.h"' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq 'TANREHandleCommand(raw, &reResponse, &reRewritten)' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq 'TANHookHandleCommand(fd, raw)' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq '!re evidence begin|input|status|end' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq '!re trace add|list|log|remove|clear' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq '!re hook|intercept' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq '!re mem read|patch' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq 'tan_applyMemoryPatch' "$repo/src/plugin/ODConsoleMemory.m"
grep -Fq '内存补丁账本' "$repo/src/plugin/ODConsoleMemory.m"
grep -Fq 'for (UIWindow *window in UIApplication.sharedApplication.windows)' \
    "$repo/src/plugin/TANReverseEvidence.m"
grep -Fq 'indexOfObjectIdenticalTo:window' "$repo/src/plugin/TANReverseEvidence.m"
grep -Fq 'seq=%llu thread=%p' "$repo/src/plugin/TANHookConsole.m"
grep -Fq 'TTL_EXPIRED' "$repo/src/plugin/TANHookConsole.m"
grep -Fq 'NSString stringWithFormat:@"%@|%@|%lld"' "$repo/src/plugin/TANHookConsole.m"
grep -Fq 'AUTORESTORE skip expired' "$repo/src/plugin/TANHookConsole.m"
! grep -Fq 'static void (*tan_orig_' "$repo/src/plugin/TANHookConsole.m"
grep -Fq '!hook clear' "$repo/src/plugin/TANDebugConsole.m"
grep -Fq 'rest isEqualToString:@"clear"' "$repo/src/plugin/TANHookConsole.m"
grep -Fq 'if ([s isEqualToString:@"B@:@"]) return (IMP)tan_hook_BI;' "$repo/src/plugin/TANHookConsole.m"
grep -Fq 'if ([s isEqualToString:@"v@:{CGPoint=dd}"]) return (IMP)tan_hook_vPoint;' "$repo/src/plugin/TANHookConsole.m"
grep -Fq '!re module <pid|springboard>' "$repo/src/daemon"/*.m
grep -Fq 'if ([cmd isEqualToString:@"!re"] || [cmd hasPrefix:@"!re "])' "$repo/src/daemon"/*.m

printf '!re namespace source checks passed\n'

#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-re-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src" "$repo/src/TANReverseEvidence.m" "$repo/src/TANSettingsImageEvidence.m" "$repo/src/TANWindowStateEvidence.m" "$repo/src/TANFunctionTrace.m" \
    "$repo/tests/test_re_namespace.m" \
    -framework Foundation -Wl,-undefined,dynamic_lookup \
    -o "$tmp/test_re_namespace"
"$tmp/test_re_namespace" "$tmp/evidence"

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src" -c "$repo/src/TANReverseEvidence.m" \
    -o "$tmp/TANReverseEvidence.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src" -c "$repo/src/TANFunctionTrace.m" \
    -o "$tmp/TANFunctionTrace.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src" -c "$repo/src/TANHookConsole.m" \
    -o "$tmp/TANHookConsole.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations \
    -I"$repo/tests/support/macos" -I"$repo/src" \
    -c "$repo/src/TANDebugConsole.m" \
    -o "$tmp/TANDebugConsole.o"
clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/tests/support/macos" -I"$repo/src" \
    -c "$repo/tests/test_hook_evidence_output.m" \
    -o "$tmp/test_hook_evidence_output.o"
clang "$repo/src/TANSettingsImageEvidence.m" "$repo/src/TANWindowStateEvidence.m" -fobjc-arc "$tmp/TANReverseEvidence.o" "$tmp/TANFunctionTrace.o" "$tmp/TANHookConsole.o" \
    "$tmp/TANDebugConsole.o" "$tmp/test_hook_evidence_output.o" \
    -framework Foundation -framework CoreGraphics \
    -Wl,-undefined,dynamic_lookup \
    -o "$tmp/test_hook_evidence_output"
"$tmp/test_hook_evidence_output" "$tmp/hook-evidence"

grep -Fq 'TANReverseEvidence.m' "$repo/Makefile"
grep -Fq '#import "TANReverseEvidence.h"' "$repo/src/TANDebugConsole.m"
grep -Fq 'TANREHandleCommand(raw, &reResponse, &reRewritten)' "$repo/src/TANDebugConsole.m"
grep -Fq 'TANHookHandleCommand(fd, raw)' "$repo/src/TANDebugConsole.m"
grep -Fq '!re evidence begin|input|status|end' "$repo/src/TANDebugConsole.m"
grep -Fq '!re trace add|list|log|remove|clear' "$repo/src/TANDebugConsole.m"
grep -Fq '!re hook|intercept' "$repo/src/TANDebugConsole.m"
grep -Fq '!re mem read|patch' "$repo/src/TANDebugConsole.m"
grep -Fq 'tan_applyMemoryPatch' "$repo/src/TANDebugConsole.m"
grep -Fq '内存补丁账本' "$repo/src/TANDebugConsole.m"
grep -Fq 'for (UIWindow *window in UIApplication.sharedApplication.windows)' \
    "$repo/src/TANReverseEvidence.m"
grep -Fq 'indexOfObjectIdenticalTo:window' "$repo/src/TANReverseEvidence.m"
grep -Fq 'seq=%llu thread=%p' "$repo/src/TANHookConsole.m"
grep -Fq 'TTL_EXPIRED' "$repo/src/TANHookConsole.m"
grep -Fq 'NSString stringWithFormat:@"%@|%@|%lld"' "$repo/src/TANHookConsole.m"
grep -Fq 'AUTORESTORE skip expired' "$repo/src/TANHookConsole.m"
! grep -Fq 'static void (*tan_orig_' "$repo/src/TANHookConsole.m"
grep -Fq '!hook clear' "$repo/src/TANDebugConsole.m"
grep -Fq 'rest isEqualToString:@"clear"' "$repo/src/TANHookConsole.m"
grep -Fq 'if ([s isEqualToString:@"B@:@"]) return (IMP)tan_hook_BI;' "$repo/src/TANHookConsole.m"
grep -Fq 'if ([s isEqualToString:@"v@:{CGPoint=dd}"]) return (IMP)tan_hook_vPoint;' "$repo/src/TANHookConsole.m"
grep -Fq '!re module <pid|springboard>' "$repo/src/odebugd.m"
grep -Fq 'if ([cmd isEqualToString:@"!re"] || [cmd hasPrefix:@"!re "])' "$repo/src/odebugd.m"

printf '!re namespace source checks passed\n'

#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/odebug-rescue-transactions.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

clang -fobjc-arc -Werror -Wall -Wextra -Wno-unused-parameter \
    -I"$repo/src/shared" -I"$repo/src/plugin" -I"$repo/src/daemon" \
    "$repo/src/daemon/ODLayoutRescue.m" "$repo/src/daemon/ODRescueTransactions.m" \
    "$repo/tests/test_rescue_transactions.m" -framework Foundation \
    -o "$tmp/test_rescue_transactions"
"$tmp/test_rescue_transactions" "$tmp/state" "$tmp/fixture" "$tmp/jbroot"

grep -Fq '$(wildcard src/daemon/*.m)' "$repo/Makefile"
grep -Fq 'cmdRescue([cmd substringFromIndex:7])' "$repo/src/daemon"/*.m
grep -Fq 'cmdReplica([cmd substringFromIndex:8])' "$repo/src/daemon"/*.m
grep -Fq 'odebug-replica-manifest-v1' "$repo/src/daemon/ODRescueTransactions.m"

printf 'rescue transaction source checks passed\n'

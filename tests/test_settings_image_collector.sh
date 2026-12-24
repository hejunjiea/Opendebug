#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
base=${TMPDIR:-/tmp}
tmp=$(mktemp -d "${base%/}/odebug-settings-image.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

for bundle in TrollOpenJBPrefs TOJBReplicaPrefs; do
    mkdir "$tmp/$bundle.bundle"
    printf '%s\n' 'int fixture_symbol(void) { return 1; }' |
        clang -x c -dynamiclib - -o "$tmp/$bundle.bundle/TrollOpenJBPrefs"
done
for image in TrollOpenJB TrollOpenJBReplica TrollOpenKeyboardReplica; do
    printf '%s\n' 'int fixture_runtime(void) { return 1; }' |
        clang -x c -dynamiclib - -o "$tmp/$image.dylib"
done
clang -fobjc-arc -Wall -Wextra -Werror "$repo/tests/test_settings_image_collector.m" \
    -framework Foundation -o "$tmp/test"
case "$tmp" in /private/tmp/*) tmp="/tmp/${tmp#/private/tmp/}" ;; esac
original="$tmp/TrollOpenJBPrefs.bundle/TrollOpenJBPrefs"
candidate="$tmp/TOJBReplicaPrefs.bundle/TrollOpenJBPrefs"
"$tmp/test" "$original" "$candidate" "$tmp"
python3 -B "$repo/tools/odebug_settings_image_identity.py" "$tmp/original.json" "$tmp/candidate.json" \
    --original-prefs "$original" --candidate-prefs "$candidate"

#!/bin/sh
set -eu
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
script=layout/usr/libexec/odebug-ensure-safe-marker
mkdir -p "$root/basebin" "$root/mobile"
printf 'keep' > "$root/basebin/.safe_mode"
sh "$script" "$root/basebin/.safe_mode" /var/mobile/.eksafemode
test "$(cat "$root/basebin/.safe_mode")" = keep
rm "$root/basebin/.safe_mode"
sh "$script" "$root/basebin/.safe_mode" /var/mobile/.eksafemode
test "$(readlink "$root/basebin/.safe_mode")" = /var/mobile/.eksafemode
rm "$root/basebin/.safe_mode"
ln -s /custom/marker "$root/basebin/.safe_mode"
sh "$script" "$root/basebin/.safe_mode" /var/mobile/.eksafemode
test "$(readlink "$root/basebin/.safe_mode")" = /custom/marker

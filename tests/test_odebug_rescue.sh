#!/bin/sh
set -eu

repo=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
script="$repo/layout/usr/libexec/odebug-rescue"
control_version=$(awk '/^Version:/{print $2; exit}' "$repo/control")
grep -Fq "NSString *gVersion = @\"$control_version\";" "$repo/src/daemon"/*.m

for plist in \
    "$repo/layout/basebin/LaunchDaemons/com.tanyou.odebug-rescue.plist" \
    "$repo/layout/Library/LaunchDaemons/com.tanyou.odebug-rescue-repair.plist" \
    "$repo/layout/usr/share/odebugd/com.tanyou.odebug-rescue.plist"; do
    grep -Fq '/var/jb/usr/libexec/odebug_rescue_launcher' "$plist"
    ! grep -q '<string>/var/mobile/Library/Logs/odebug-rescue</string>' "$plist"
    ! grep -q '<string>/bin/sh</string>' "$plist"
    ! grep -q '@JBROOT@' "$plist"
done

grep -Fq 'RESCUE_HELPER=/var/mobile/Library/Logs/odebug-rescue' \
    "$repo/layout/DEBIAN/postinst"
grep -Fq 'cp -f "$RESCUE_HELPER_SOURCE" "$RESCUE_HELPER"' \
    "$repo/layout/DEBIAN/postinst"
grep -Fq 'rm -f /var/mobile/Library/Logs/odebug-rescue' \
    "$repo/layout/DEBIAN/postrm"
grep -Fq '"$LCTL" bootout "$rescue_domain/$rescue_label"' \
    "$repo/layout/DEBIAN/postinst"
grep -Fq 'installStableRescueHelper();' "$repo/src/daemon"/*.m
grep -Fq '@"/var/mobile/Library/Logs/odebug-rescue"' "$repo/src/daemon"/*.m
grep -Fq '/usr/libexec/odebug_rescue_launcher' "$repo/src/daemon"/*.m
grep -Fq '/var/jb/usr/libexec/odebug_rescue_launcher' "$repo/layout/DEBIAN/postinst"
grep -Fq '!run <路径> [参数]' "$repo/src/daemon"/*.m
grep -Fq 'NSString *cmdRunCapture(NSString *arg)' "$repo/src/daemon"/*.m
grep -Fq 'if ([cmd hasPrefix:@"!run "])' "$repo/src/daemon"/*.m
grep -Fq '!notify <name>' "$repo/src/daemon"/*.m
grep -Fq 'NSString *cmdNotify(NSString *arg)' "$repo/src/daemon"/*.m
grep -Fq 'if ([cmd hasPrefix:@"!notify "])' "$repo/src/daemon"/*.m
grep -Fq 'posix_spawn rc=%d error=%d pid=%d' "$repo/src/daemon"/*.m
grep -Fq '❌ posix_spawn(%@) rc=%d error=%d' "$repo/src/daemon"/*.m
grep -Fq 'rc, rc, pid' "$repo/src/daemon"/*.m
! grep -Fq 'int spawnErrno = errno;' "$repo/src/daemon"/*.m
grep -Fq 'sign_for_launchd "$RESCUE_HELPER_SOURCE" "$RESCUE_ENT" "rescue launcher"' \
    "$repo/layout/DEBIAN/postinst"
grep -Fq 'sign_for_launchd "$RESCUE_HELPER" "$RESCUE_ENT" "staged rescue launcher"' \
    "$repo/layout/DEBIAN/postinst"
! grep -Fq 'RESCUE_HELPER_SOURCE="$ACTIVE_JBROOT/usr/libexec/odebug-rescue"' \
    "$repo/layout/DEBIAN/postinst"
sign_source_line=$(grep -nF 'sign_for_launchd "$RESCUE_HELPER_SOURCE"' \
    "$repo/layout/DEBIAN/postinst" | cut -d: -f1)
odebug_bootstrap_line=$(grep -nF '"$LCTL" bootstrap system "$SVC"' \
    "$repo/layout/DEBIAN/postinst" | cut -d: -f1)
test "$sign_source_line" -lt "$odebug_bootstrap_line"
grep -Fq 'odebug_rescue_launcher_FILES = $(wildcard src/rescue/*.c)' "$repo/Makefile"
grep -Fq 'odebug_rescue_launcher_INSTALL_PATH = /usr/libexec' "$repo/Makefile"
grep -Fq 'setenv("ODEBUG_RESCUE_JBROOT", root, 1);' "$repo/src/rescue/odebug_rescue_launcher.c"
grep -Fq '"--probe-port"' "$repo/src/rescue/odebug_rescue_launcher.c"
grep -Fq 'for label in "$LABEL" "$EARLY_LABEL" "$REPAIR_LABEL"' \
    "$repo/layout/usr/libexec/odebug-rescue"

make_fixture() {
    fixture=$(mktemp -d "${TMPDIR:-/tmp}/odebug-rescue-test.XXXXXX")
    mkdir -p "$fixture/jbroot/usr/bin" "$fixture/jbroot/usr/libexec" \
        "$fixture/jbroot/basebin/LaunchDaemons" "$fixture/jbroot/usr/share/odebugd" \
        "$fixture/jbroot/Library/LaunchDaemons" "$fixture/jbroot/var/log" \
        "$fixture/state"
    : >"$fixture/jbroot/usr/bin/odebugd"
    chmod +x "$fixture/jbroot/usr/bin/odebugd"
    : >"$fixture/jbroot/Library/LaunchDaemons/com.tanyou.odebugd.plist"
    printf 'keep-safe-mode\n' >"$fixture/jbroot/basebin/.safe_mode"
    printf '<plist><string>/var/mobile/Library/Logs/odebug-rescue</string></plist>\n' \
        >"$fixture/jbroot/usr/share/odebugd/com.tanyou.odebug-rescue.plist"

    cat >"$fixture/launchctl" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_CALLS"
label=${2##*/}
case "$1" in
    print)
        [ -f "$FAKE_STATE_DIR/$label" ] || exit 1
        domain=$(cat "$FAKE_STATE_DIR/$label.domain" 2>/dev/null || printf 'user/501')
        printf '%s/%s = {\n\tstate = running\n\tpid = %s\n}\n' \
            "$domain" "$label" "$FAKE_LIVE_PID"
        exit 0
        ;;
    bootstrap)
        label=$(basename "$3" .plist)
        if [ "$2" = user/501 ] && [ "${FAKE_MODE:-healthy}" = userfail ]; then
            echo 'user bootstrap denied' >&2
            exit 1
        fi
        : >"$FAKE_STATE_DIR/$label"
        printf '%s\n' "$2" >"$FAKE_STATE_DIR/$label.domain"
        exit 0
        ;;
    kickstart)
        if [ "${FAKE_MODE:-healthy}" = kickrecover ]; then
            rm -f "$FAKE_UNHEALTHY"
            exit 0
        fi
        echo 'synthetic kickstart failure' >&2
        exit 1
        ;;
    bootout)
        rm -f "$FAKE_STATE_DIR/$label" "$FAKE_STATE_DIR/$label.domain"
        exit 0
        ;;
    load)
        exit 0
        ;;
esac
exit 1
FAKE
    chmod +x "$fixture/launchctl"

    cat >"$fixture/probe" <<'FAKE'
#!/bin/sh
[ ! -f "$FAKE_UNHEALTHY" ]
FAKE
    chmod +x "$fixture/probe"
    : >"$fixture/calls"
}

invoke_fixture() {
    mode=$1
    cooldown=${2:-0}
    FAKE_MODE=$mode FAKE_CALLS="$fixture/calls" FAKE_STATE_DIR="$fixture/state" \
        FAKE_UNHEALTHY="$fixture/unhealthy" FAKE_LIVE_PID="$$" \
        ODEBUG_RESCUE_JBROOT="$fixture/jbroot" \
        ODEBUG_RESCUE_LAUNCHCTL="$fixture/launchctl" \
        ODEBUG_RESCUE_PORT_PROBE="$fixture/probe" \
        ODEBUG_RESCUE_COOLDOWN="$cooldown" \
        ODEBUG_RESCUE_COOLDOWN_FILE="$fixture/cooldown" \
        ODEBUG_RESCUE_WAIT_ATTEMPTS=2 \
        ODEBUG_RESCUE_DOMAINS='user/501 system' \
        ODEBUG_RESCUE_LOG="$fixture/jbroot/var/log/rescue.log" \
        sh "$script"
}

run_case() {
    mode=$1
    make_fixture
    case "$mode" in
        absent|userfail) ;;
        *) : >"$fixture/state/com.tanyou.odebugd"; printf 'user/501\n' >"$fixture/state/com.tanyou.odebugd.domain" ;;
    esac
    case "$mode" in
        kickrecover|kickfail) : >"$fixture/unhealthy" ;;
    esac
    if invoke_fixture "$mode" 0; then last_rc=0; else last_rc=$?; fi
}

run_case healthy
test "$last_rc" -eq 0
grep -q '^print user/501/com.tanyou.odebugd$' "$fixture/calls"
! grep -q '^kickstart ' "$fixture/calls"
! grep -q '^bootout ' "$fixture/calls"
! grep -q '^bootstrap ' "$fixture/calls"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

run_case kickrecover
test "$last_rc" -eq 0
grep -q '^kickstart -k user/501/com.tanyou.odebugd$' "$fixture/calls"
grep -q 'registered com.tanyou.odebugd is unhealthy' "$fixture/jbroot/var/log/rescue.log"
grep -q 'recovered com.tanyou.odebugd after kickstart' "$fixture/jbroot/var/log/rescue.log"
! grep -q '^bootout ' "$fixture/calls"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

run_case absent
test "$last_rc" -eq 0
grep -q '^bootstrap user/501 ' "$fixture/calls"
grep -q 're-registered com.tanyou.odebugd in user/501' "$fixture/jbroot/var/log/rescue.log"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

run_case userfail
test "$last_rc" -eq 0
grep -q '^bootstrap user/501 ' "$fixture/calls"
grep -q '^bootstrap system ' "$fixture/calls"
grep -q 're-registered com.tanyou.odebugd in system' "$fixture/jbroot/var/log/rescue.log"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

run_case kickfail
test "$last_rc" -ne 0
grep -q '^kickstart -k user/501/com.tanyou.odebugd$' "$fixture/calls"
grep -q '^bootout user/501/com.tanyou.odebugd$' "$fixture/calls"
grep -q '^bootstrap user/501 ' "$fixture/calls"
grep -q 'rebootstrapped com.tanyou.odebugd but it is still unhealthy' \
    "$fixture/jbroot/var/log/rescue.log"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

make_fixture
: >"$fixture/state/com.tanyou.odebugd"
printf 'user/501\n' >"$fixture/state/com.tanyou.odebugd.domain"
: >"$fixture/unhealthy"
if invoke_fixture kickfail 300; then first_rc=0; else first_rc=$?; fi
test "$first_rc" -ne 0
kickstarts_before=$(grep -c '^kickstart ' "$fixture/calls" || true)
if invoke_fixture kickfail 300; then second_rc=0; else second_rc=$?; fi
test "$second_rc" -ne 0
kickstarts_after=$(grep -c '^kickstart ' "$fixture/calls" || true)
test "$kickstarts_before" -eq "$kickstarts_after"
grep -q 'recovery suppressed by 300s cooldown' "$fixture/jbroot/var/log/rescue.log"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

make_fixture
# Run repair-basebin directly with the same fixture.
FAKE_MODE=absent FAKE_CALLS="$fixture/calls" FAKE_STATE_DIR="$fixture/state" \
    FAKE_UNHEALTHY="$fixture/unhealthy" FAKE_LIVE_PID="$$" \
    ODEBUG_RESCUE_JBROOT="$fixture/jbroot" \
    ODEBUG_RESCUE_LAUNCHCTL="$fixture/launchctl" \
    ODEBUG_RESCUE_PORT_PROBE="$fixture/probe" \
    ODEBUG_RESCUE_COOLDOWN=0 \
    ODEBUG_RESCUE_COOLDOWN_FILE="$fixture/cooldown" \
    ODEBUG_RESCUE_WAIT_ATTEMPTS=2 \
    ODEBUG_RESCUE_DOMAINS='system' \
    ODEBUG_RESCUE_LOG="$fixture/jbroot/var/log/rescue.log" \
    sh "$script" --repair-basebin
early_plist="$fixture/jbroot/basebin/LaunchDaemons/com.tanyou.odebug-rescue.plist"
test -f "$early_plist"
grep -Fq '/var/mobile/Library/Logs/odebug-rescue' "$early_plist"
! grep -q '@JBROOT@' "$early_plist"
grep -q '^bootstrap system .*com.tanyou.odebug-rescue.plist$' "$fixture/calls"
grep -q '^bootstrap system .*com.tanyou.odebugd.plist$' "$fixture/calls"
test "$(cat "$fixture/jbroot/basebin/.safe_mode")" = keep-safe-mode

printf 'odebug-rescue tests passed\n'

# Replica guard postinst verification mode

## Observed problem

The TrollOpen replica package contains three root-owned TweakInject plists and
Choicy state. A normal iOS MCP `run_command` runs as `mobile`, so this command
cannot switch the package:

```text
tojb-replica-control replica-enable
```

The observed failure is:

```text
cannot switch replica plist TrollOpenJBReplica.plist: Operation not permitted
```

The authorized path is the package postinst one-shot marker, consumed by dpkg
running as root. Doing that manually required separate marker upload, package
upload, dpkg invocation, SpringBoard reload, and mode verification.

## Changes

`tools/odebug_replica_guard.py` now supports:

- `--verification-mode replica-enable`
- `--verification-mode original-enable`
- `--respring-after-install`

When a verification mode is selected, the tool writes
`<active-jbroot>/var/mobile/TOJBReplica/.verification-mode` before `!dpkg`.
The package postinst consumes that file and performs the root-owned transaction.

The package install command now uses the device path returned by the uploader.
It no longer prepends `/rootfs/private`, which does not match the active
roothide path used by this device's dpkg view.

`--respring-after-install` is opt-in. It issues one `!safe respring` only after
dpkg succeeds, so callers can keep the three-reload safety budget explicit.

## Dry-run example

```sh
python3 tools/odebug_replica_guard.py \
  --host 172.20.10.1 \
  --token-file ~/.odebug_token \
  --name tojb-replica-switch \
  --path /var/containers/Bundle/Application/.jbroot-*/usr/lib/TweakInject/TrollOpenJBReplica.dylib \
  --deb com.replica.tojb_2.0.1_iphoneos-arm64e.deb \
  --verification-mode replica-enable \
  --respring-after-install \
  --dry-run
```

The dry-run prints the marker, dpkg and reload stages without contacting the
device.

## Verification

- `tests.test_replica_guard`: `4/4`.
- OpenDebug full Python suite: `104/104`.
- The install path correction was exercised on iPhone16,2 / iOS 17.2.1:
  `!dpkg <active-jbroot>/var/tmp/odebug-guard-*.deb` moved the controller from
  replica mode to the original group, after which one SpringBoard reload loaded
  only the original modules.

## Boundaries

This helper does not unlock a device. SpringBoard reloads commonly leave iOS at
the lock screen, and visible behavior verification still requires the user's
normal authentication.

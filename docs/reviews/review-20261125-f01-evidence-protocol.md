# OpenDebug 1.0.186: F01 evidence protocol hardening

Date: 2026-11-25

## Outcome

OpenDebug `1.0.186` was built for arm64 and arm64e, installed on the iPhone,
and restarted with SpringBoard. Python regression: `77/77`.

The DEB is:

`packages/com.tanyou.odebug_1.0.186_iphoneos-arm64e.deb`

SHA-256:

`313966072aa5c4a6428e2c6ff9ace6973555ee025f1ec2fedff5aa5eedc1f274`

## Changes found from real F01 execution

1. `!ps` now exists on `4321` as well as `4322`.
2. Plain and hook responses on `4321` end with `__ODEBUG_END__`; the runner no
   longer waits 1.5 seconds after every command.
3. `!re trace log` records a file offset before the first hook and returns only
   content appended by the current hook session.
4. `!notify watch/list/log/clear` observes Darwin notifications in SpringBoard
   without posting notifications or changing preferences. `log` returns only
   entries at or after the newest `WATCH-START`.
5. The scenario runner treats `格式错` and `FAIL:` as device rejection and
   accepts per-step timeout.
6. Replica upload resolves the current jbroot, uses its real `var/tmp`, frames
   each upload response through `__ODEBUG_END__`, and verifies visibility before
   returning the path.

## Device results

- `4322` identified as odebugd `1.0.186`, PID `49538`.
- `4321` listed SpringBoard PID `49660`.
- Safe-mode marker absent.
- A notification posted through `4322` was received by the `4321` watcher,
  proving the Darwin observation path.
- F01 original `enabled=true -> false` changed only:
  - original hash `8e4e922d...c9f -> 36405f04...383`;
  - replica hash stayed `6289fa54...385d`.
- Preferences PID `50290` and SpringBoard PID `49660` remained unchanged
  through the write.
- An earlier negative result was a scheduling error: the toggle happened
  before a later `WATCH-START`. The corrected run polled both
  `!notify list` and `!re trace list` until observer/hook activation was
  visible, then toggled once.
- The corrected run received the exact `prefs-updated` notification after
  `WATCH-START` and recorded six SpringBoard
  `NSUserDefaults persistentDomainForName:` invocations in the same PID.
- Original state was restored to enabled true, using one normal Root respring.
  SpringBoard PID `50355` loaded the original runtime modules, the marker was
  absent and the preference hash returned to `8e4e922d...c9f`.
- Replica-exclusive SpringBoard PID `50389` loaded only the replica group and
  ODebug. The device then locked. Choicy was restored byte-identically to the
  original allow group, but the current process remains replica until a normal
  unlocked SpringBoard reload.

Preferences rejects Frida agent attach/spawn on this device with
`EXC_GUARD / GUARD_TYPE_MACH_PORT`. Those tool-induced crashes are recorded
separately and the path was not retried.

## Evidence

- `evidence/device/opendebug-1.0.185-install-20261125/`
- `evidence/device/opendebug-1.0.186-install-20261125/`
- `evidence/device/f01-notification-correct-window-20261125/result.json`
- `evidence/device/f01-replica-exclusive-20261125/result.json`
- `evidence/device/f01-preferences-frida-20261125/result.json`

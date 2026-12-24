# OpenDebug 1.0.182 process-list and upload-path hardening

Date: 2026-11-25

## Problems observed on device

1. The F01 scenario used `!ps SpringBoard` on port `4321` and received `格式错`.
   `!ps` existed only in the `4322` daemon. A valid three-stage scenario could not
   verify Preferences and SpringBoard PIDs when all `!re trace` commands had to
   stay on `4321`.
2. `odebug_replica_guard.py` uploaded to `/var/mobile/Media`, then `/tmp` during
   diagnosis. `!pute` could report success while `!dpkg` could not see the file.
   The upload reader also stopped at the first newline instead of
   `__ODEBUG_END__`, allowing responses to cross chunk boundaries.

## Changes

- `1.0.182` adds read-only `!ps [过滤]` to the `4321` console.
  It uses `sysctl(KERN_PROC_ALL)`, prints `pid/uid/name`, filters
  case-insensitively and caps output at 400 rows.
- The uploader resolves the current jbroot from `!safe status`, writes to
  `<jbroot>/var/tmp`, reads every chunk through `__ODEBUG_END__`, and verifies
  the final filename with `!ls` before returning it to the caller.

## Verification

- OpenDebug Python suite: `71/71`.
- Theos build: arm64 and arm64e succeeded and signed.
- DEB: `packages/com.tanyou.odebug_1.0.182_iphoneos-arm64e.deb`.
- DEB SHA-256:
  `7a65d0a2e12a6802e151ee0ee4b7b23587efde1757996f38a8ba7c655cf101e6`.
- Device install through iOS MCP succeeded. The install triggered the only
  SpringBoard reload in this batch.
- `4322` identified as odebugd `1.0.182`, PID `44345`.
- `4321` now returns:
  `44467 用户ID=501 SpringBoard` for `!ps SpringBoard`.
- `!ps Preferences` returned zero rows when Preferences was not running.
- The same SpringBoard loaded the original `AATrollOpenUnlock.dylib`,
  `TrollOpenJB.dylib`, `TrollOpenKeyboard.dylib` and `ODebug.dylib`.
- Safe-mode marker: absent.
- Temporary downloaded packages created for diagnosis were removed and checked
  `GONE`.

## Boundary

The process list is observational and does not prove module ownership,
preference-domain isolation or feature behavior. `!ps` output supplements the
scenario's module, selector, trace, screenshot and hash checks.

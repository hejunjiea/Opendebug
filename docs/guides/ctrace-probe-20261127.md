# OpenDebug C trace probe (wave12 candidate)

This backend is an evidence observer, not a behavior PASS signal.

## Command

```text
!re ctrace list
!re ctrace add <module> <arm64|arm64e> <uuid> <sha256> --ttl 40 <offset>...
!re ctrace log [lines]
!re ctrace list|status
!re ctrace remove <group>
!re ctrace clear
```

The add command validates one uniquely matched dyld image, CPU subtype, `LC_UUID`,
the file SHA-256, an executable segment, image-relative offset, 4-byte alignment,
and the Wave12 evidence allowlist before installing any probe. The first
allowlist is:

```text
0x432F4 0x41440  (F02 C38)
0x43490 0x415C4  (F02 C40)
0x43854 0x41954  (F02 timer)
0x6111C 0x5DE68  (F02 C60)
0x43338 0x41480  (F02 C68)
0x60F70 0x5DCE4  (F03 C50)
0x61084 0x5DDE4  (F03 C58)
```

TTL is fixed at 40 seconds. Installation is grouped and reverse-rolled-back on
partial failure. `remove` requires the group to exist; `clear` only clears the C
trace registry. A `status` result marked `STALE` must never be treated as a live
observation.

## Register capture

The arm64/arm64e trampoline snapshots `x0-x8`, `q0-q7`, caller LR, thread and
sequence. It restores the original argument registers and tail-calls the
substrate trampoline. The log records raw values only; it does not guess C
parameter types or return semantics.

## Probe runner

`tools/odebug_ctrace_probe.py` sends one `add` group, verifies the group remains
active before and after the observation window, reads the log, then attempts
`remove`, `clear`, and a final `list`. An install ambiguity, module mismatch,
timeout, missing group, or cleanup uncertainty is `BLOCKED`; a syntactically
empty log with a valid active window is `NO_CALLS`, not a business pass.

The device package was not installed in wave12. Runtime PAC behavior,
substrate restore, C argument values and all visible F02/F03 outcomes remain
unverified.

## Wave13 device result

The package was installed once on an iPhone 15 Pro Max. Module identity, UUID
and the device slice SHA passed, but a real drag changed the SpringBoard PID
and no `[TANCtrace]` enter/leave records were produced. OpenDebug was rolled
back to `1.0.193-2`. Current source now fail-closes `!re ctrace add` with
`BLOCKED: C trace wrapper ABI unverified` until the arm64e PAC call and the
generic stack-frame return context are proven safe.

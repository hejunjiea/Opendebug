# `!eval` scalar ABI review

The old evaluator treated every return value as `id`. A method returning
integer `1` therefore reached `objc_retain(0x1)` and crashed SpringBoard.

`TANDebugConsole.m` now reads `method_getReturnType` before dispatch:

- object and class returns remain objects;
- BOOL and integer widths are boxed as numbers;
- float and double use the floating-point ABI;
- void, pointers, SEL, C strings and unsupported aggregate returns are
  reported without object retention.

Both `!eval` and the short `[target selector]` form use the same dispatcher.

Verification:

- Theos arm64/arm64e package build passed.
- All 43 OpenDebug tests passed.
- `git diff --check` passed.
- On-device scalar evaluation returned `3` without terminating SpringBoard.
- Package `com.tanyou.odebug_1.0.181-5+debug_iphoneos-arm64e.deb`
  has SHA-256
  `78997a5846090b4358e76a86bf2995392e3fd163fa8c39346f8d7d32ff81e1f8`.

Separate device limitation: a Frida geometry-update block caused a later
SpringBoard SIGBUS in `-[UIWindowScene requestGeometryUpdateWithPreferences:errorHandler:]`.
That crash is independent of this evaluator fix and is recorded in the
TrollOpen F03 evidence.

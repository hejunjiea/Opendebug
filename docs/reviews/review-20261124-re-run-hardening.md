# 2026-11-24 evidence-run hardening

The replica workflow accepts a dynamic result only when the response belongs to
the current request and the complete evidence file was retrieved.

## Fixes

1. `tools/ida_mcp_http.py` no longer accepts an arbitrary valid JSON-RPC object
   when no event matches the request ID. Notifications without an ID still
   accept the server acknowledgement, while tool and initialize requests now
   fail with the expected and observed IDs.
2. `tools/odebug_re_run.py` recognizes `__ODEBUG_END__` before the quiet-period
   fallback. This prevents a long device command from being truncated at an
   internal pause when the daemon provides an explicit terminator.
3. An empty command reply is now an error. The connection banner is retained
   only for diagnostics and can no longer be reported as a successful command
   response.
4. Evidence chunk reads now require the same path, expected offset, complete
   file size, base64 encoding and decoded length. A root evidence document with
   `truncated: true` is rejected before `evidence.json` is written.

## Verification

- Targeted IDA MCP HTTP tests: 3/3.
- Targeted evidence-run tests: 10/10.
- Full OpenDebug Python suite: 48/48.
- Python compilation and `git diff --check`: pass.
- Real IDA 13337 smoke request for `0x5B708`: matched request ID `2`, valid
  result, no tool error.
- Scenario template dry run: six commands, no error.

These checks prove request/response integrity in the host tools. They do not
replace a device scenario run or prove the target function executed.

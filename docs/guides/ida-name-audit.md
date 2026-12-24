# IDA replica-name audit

`tools/odebug_ida_name_audit.py` verifies a project-side replica naming record
against the corresponding IDA database. It is read-only and never imports or
calls `rename`, comment mutation or `idb_save`.

The audit checks:

- The current function name at every recorded address matches `newName` or
  `new_name`.
- Every checked function has a recorded Chinese comment fragment that can be
  found inside the function body.
- Optional globals match their recorded `g_TOJB*` names.
- A recorded `idbSave`, `idb_save` or `saved` value reports a successful save.
- Entries without a new name are reported as skipped, which keeps intentionally
  unfinished `sub_*` functions visible in the audit.

## Usage

```bash
python3 tools/odebug_ida_name_audit.py \
  /absolute/path/to/record.json \
  --port 13337 \
  --json
```

`--comment-contains` applies one mandatory fragment to every checked function.
`--dry-run` labels the report while retaining the same read-only MCP calls.

## Exit status

- `0`: all checked functions, globals and save provenance passed.
- `1`: at least one name or comment check failed.
- `2`: record parsing or MCP communication failed.

The audit proves IDB naming and stored comments. It does not prove runtime
wiring, package installation or device acceptance.

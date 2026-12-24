#!/usr/bin/env python3
"""Audit replica rename records against an IDA Pro MCP instance.

This tool is intentionally read-only. It never calls rename, comment mutation,
or idb_save tools. A recorded top-level save result is audited as provenance,
while --dry-run additionally labels the report as a planned read-only audit.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path
from typing import Any

try:
    from ida_mcp_http import McpHttp
except ImportError:  # Allows importing the module as tools.odebug_ida_name_audit.
    from tools.ida_mcp_http import McpHttp


SCHEMA = "odebug-ida-name-audit-v1"
COMMENT_FIELDS = (
    "expectedCommentFragment",
    "expected_comment_fragment",
    "commentFragment",
    "comment_fragment",
    "commentContains",
    "comment_contains",
    "expectedComment",
    "expected_comment",
)
COMMENT_TEXT_FIELDS = ("comment", "chineseComment", "idaComment", "ida_comment")
NAME_FIELDS = ("newName", "new_name")


class AuditError(RuntimeError):
    """Raised when the record or MCP response cannot be audited safely."""


def parse_address(value: Any) -> int:
    if isinstance(value, int):
        if value < 0:
            raise AuditError(f"negative address: {value}")
        return value
    text = str(value or "").strip()
    if text.startswith("sub_"):
        text = "0x" + text[4:]
    try:
        address = int(text, 0)
    except ValueError as error:
        raise AuditError(f"invalid address: {value!r}") from error
    if address < 0:
        raise AuditError(f"negative address: {value!r}")
    return address


def hex_address(value: Any) -> str:
    return hex(parse_address(value))


def compact_fragment(text: str) -> str:
    """Return a stable leading fragment suitable for rendered comment search."""
    for line in text.splitlines():
        candidate = line.strip()
        if candidate:
            return candidate[:80]
    return ""


def expected_fragment(
    item: dict[str, Any],
    *,
    cli_fragment: str | None = None,
) -> tuple[str, str]:
    if cli_fragment:
        return cli_fragment, "cli"
    for field in COMMENT_FIELDS:
        value = item.get(field)
        if isinstance(value, str) and value.strip():
            return value.strip(), field
    for field in COMMENT_TEXT_FIELDS:
        value = item.get(field)
        if isinstance(value, str) and value.strip():
            return compact_fragment(value), field
    return "", "unavailable"


def expected_name(item: dict[str, Any]) -> str:
    for field in NAME_FIELDS:
        value = item.get(field)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ""


def tool_payload(response: dict[str, Any], tool: str) -> Any:
    """Extract structuredContent or the JSON text fallback from tools/call."""
    result = response.get("result")
    if not isinstance(result, dict):
        raise AuditError(f"{tool}: malformed MCP result")
    if result.get("isError"):
        detail = result.get("content")
        raise AuditError(f"{tool}: MCP reported an error: {detail!r}")
    structured = result.get("structuredContent")
    if structured is not None:
        return structured
    content = result.get("content")
    if isinstance(content, list):
        for entry in content:
            if not isinstance(entry, dict) or entry.get("type") != "text":
                continue
            text = entry.get("text")
            if not isinstance(text, str):
                continue
            try:
                return json.loads(text)
            except json.JSONDecodeError:
                continue
    raise AuditError(f"{tool}: response has no structured or JSON text payload")


def _unwrap_rows(payload: Any, key: str) -> list[Any]:
    if isinstance(payload, list):
        return payload
    if isinstance(payload, dict):
        for candidate in (key, "result", "data"):
            value = payload.get(candidate)
            if isinstance(value, list):
                return value
    return []


def _lookup_by_address(client: McpHttp, addresses: list[str]) -> dict[str, Any]:
    if not addresses:
        return {}
    payload = tool_payload(client.call("lookup_funcs", {"queries": addresses}), "lookup_funcs")
    rows = _unwrap_rows(payload, key="results")
    found: dict[str, Any] = {}
    for row in rows:
        if not isinstance(row, dict):
            continue
        function = row.get("fn")
        if not isinstance(function, dict):
            continue
        try:
            address = hex_address(function.get("addr") or row.get("query"))
        except AuditError:
            continue
        found[address] = function
    return found


def _function_comment(
    client: McpHttp,
    address: str,
    size: Any,
    fragment: str,
) -> dict[str, Any]:
    if not fragment:
        return {
            "ok": False,
            "fragment": "",
            "source": "unavailable",
            "error": "record does not provide a comment or fragment",
        }
    try:
        start = parse_address(address)
        end = start + parse_address(size)
    except AuditError as error:
        return {
            "ok": False,
            "fragment": fragment,
            "source": "generated",
            "error": f"cannot scope function comment search: {error}",
        }
    if end <= start:
        return {
            "ok": False,
            "fragment": fragment,
            "source": "generated",
            "error": f"invalid function extent: {hex(start)}..{hex(end)}",
        }

    payload = tool_payload(
        client.call(
            "search_text",
            {
                "pattern": fragment,
                "limit": 1,
                "start": hex(start),
                "end": hex(end),
                "include": "comments",
                "code_only": True,
                "case_sensitive": True,
            },
        ),
        "search_text",
    )
    if not isinstance(payload, dict):
        return {
            "ok": False,
            "fragment": fragment,
            "source": "generated",
            "error": "search_text returned an unexpected payload",
        }
    if payload.get("error"):
        return {
            "ok": False,
            "fragment": fragment,
            "source": "generated",
            "error": str(payload["error"]),
        }
    hits = payload.get("hits")
    matched = False
    hit_count = 0
    if isinstance(hits, list):
        for hit in hits:
            if not isinstance(hit, dict):
                continue
            matches = hit.get("matches")
            if not isinstance(matches, list):
                continue
            for match in matches:
                if (
                    isinstance(match, dict)
                    and match.get("kind") == "comment"
                    and fragment in str(match.get("text", ""))
                ):
                    hit_count += 1
                    matched = True
    result = {
        "ok": matched,
        "fragment": fragment,
        "source": "generated",
        "evidenceSource": "search_text",
        "matchCount": hit_count,
        **({} if matched else {"error": "function comment fragment not found"}),
    }
    # IDA search_text can omit comments attached to a single instruction. Limit
    # the fallback to that exact four-byte range and only when search succeeded
    # with an explicitly empty hit list.
    if end - start != 4 or hits != [] or payload.get("n", 0) != 0:
        return result
    try:
        disasm = tool_payload(
            client.call("disasm", {"addr": hex(start), "max_instructions": 1}),
            "disasm",
        )
    except (AuditError, TypeError, ValueError):
        return result
    if not isinstance(disasm, dict) or disasm.get("error"):
        return result
    asm = disasm.get("asm")
    if not isinstance(asm, dict):
        return result

    def exact_address(value: Any) -> int | None:
        try:
            if type(value) is int:
                return value
            # IDA returns instruction addresses as hex strings, often without 0x.
            return int(value, 16) if isinstance(value, str) else None
        except (TypeError, ValueError):
            return None

    if exact_address(disasm.get("addr")) != start or exact_address(asm.get("start_ea")) != start:
        return result
    lines = asm.get("lines")
    if not isinstance(lines, list) or len(lines) != 1:
        return result
    line = lines[0]
    if not isinstance(line, dict) or exact_address(line.get("addr")) != start:
        return result
    comments = line.get("comments")
    if isinstance(comments, list) and any(
        isinstance(comment, str) and fragment in comment for comment in comments
    ):
        return {
            "ok": True,
            "fragment": fragment,
            "source": "generated",
            "evidenceSource": "disasm",
            "matchCount": 1,
        }
    return result


def _global_name(client: McpHttp, address: str, expected: str) -> dict[str, Any]:
    payload = tool_payload(
        client.call(
            "entity_query",
            {
                "queries": [
                    {
                        "kind": "globals",
                        "min_addr": address,
                        "max_addr": address,
                        "count": 1,
                    }
                ]
            },
        ),
        "entity_query",
    )
    pages = _unwrap_rows(payload, key="results")
    current_name = None
    for page in pages:
        if not isinstance(page, dict):
            continue
        if page.get("error"):
            return {
                "address": address,
                "expectedName": expected,
                "currentName": None,
                "ok": False,
                "error": str(page["error"]),
            }
        data = page.get("data")
        for row in data if isinstance(data, list) else []:
            if not isinstance(row, dict):
                continue
            try:
                row_address = hex_address(row.get("addr"))
            except AuditError:
                continue
            if row_address == address:
                current_name = row.get("name")
                break
        if current_name is not None:
            break
    return {
        "address": address,
        "expectedName": expected,
        "currentName": current_name,
        "ok": current_name == expected,
        **({} if current_name == expected else {"error": "global name mismatch"}),
    }


def audit_idb_save(record: dict[str, Any]) -> dict[str, Any]:
    if "idbSave" in record:
        value = record.get("idbSave")
        field = "idbSave"
    elif "idb_save" in record:
        value = record.get("idb_save")
        field = "idb_save"
    elif "saved" in record:
        value = record.get("saved")
        field = "saved"
    else:
        return {"status": "not-recorded", "ok": None, "field": None}

    if isinstance(value, dict):
        ok = value.get("ok")
        if isinstance(ok, bool):
            status = "passed" if ok else "failed"
            return {
                "status": status,
                "ok": ok,
                "field": field,
                "path": value.get("path"),
                **({} if ok else {"error": value.get("error") or "recorded save failed"}),
            }
        path = value.get("path")
        return {
            "status": "recorded" if path else "not-recorded",
            "ok": True if path else None,
            "field": field,
            "path": path,
        }
    if isinstance(value, str) and value.strip():
        return {"status": "recorded", "ok": True, "field": field, "path": value.strip()}
    if isinstance(value, bool):
        return {"status": "passed" if value else "failed", "ok": value, "field": field}
    return {"status": "not-recorded", "ok": None, "field": field, "value": value}


def audit_record(
    client: McpHttp,
    record: dict[str, Any],
    *,
    record_path: Path,
    port: int,
    dry_run: bool,
    comment_fragment: str | None = None,
) -> dict[str, Any]:
    functions = record.get("functions", [])
    globals_values = record.get("globals", [])
    if not isinstance(functions, list):
        raise AuditError("record.functions must be a list")
    if globals_values is None:
        globals_values = []
    if not isinstance(globals_values, list):
        raise AuditError("record.globals must be a list when present")
    if not functions and not globals_values:
        # 原始 rename 响应或空项目记录不能变成“检查 0 项却通过”的绿色审计。
        # 名称/中文注释审计只有在记录至少声明一个地址时才有意义。
        raise AuditError(
            "record contains no functions or globals to audit; "
            "provide a project-side record with newName and comment fields"
        )

    active_functions: list[tuple[dict[str, Any], str, str]] = []
    function_results: list[dict[str, Any]] = []
    for index, item in enumerate(functions):
        if not isinstance(item, dict):
            function_results.append(
                {
                    "index": index,
                    "status": "failed",
                    "ok": False,
                    "errors": ["functions item must be an object"],
                }
            )
            continue
        expected = expected_name(item)
        if not expected:
            function_results.append(
                {
                    "index": index,
                    "address": item.get("address"),
                    "status": "skipped",
                    "ok": None,
                    "reason": "no newName/new_name",
                }
            )
            continue
        try:
            address = hex_address(item.get("address"))
        except AuditError as error:
            function_results.append(
                {
                    "index": index,
                    "address": item.get("address"),
                    "expectedName": expected,
                    "status": "failed",
                    "ok": False,
                    "errors": [str(error)],
                }
            )
            continue
        fragment, fragment_source = expected_fragment(
            item, cli_fragment=comment_fragment
        )
        active_functions.append((item, address, expected))
        # Append a placeholder in record order; lookup and comments fill it below.
        function_results.append(
            {
                "index": index,
                "address": address,
                "expectedName": expected,
                "_fragment": fragment,
                "_fragmentSource": fragment_source,
            }
        )

    lookup = _lookup_by_address(
        client, [address for _, address, _ in active_functions]
    )
    for result in function_results:
        if result.get("status") == "skipped" or result.get("status") == "failed":
            continue
        address = result["address"]
        current = lookup.get(address)
        current_name = current.get("name") if isinstance(current, dict) else None
        name_ok = current_name == result["expectedName"]
        if current is None:
            comment = {
                "ok": False,
                "fragment": result["_fragment"],
                "source": result["_fragmentSource"],
                "error": "function lookup failed",
            }
        else:
            comment = _function_comment(
                client, address, current.get("size", 0), result["_fragment"]
            )
            comment["source"] = result["_fragmentSource"]
        errors = []
        if not name_ok:
            errors.append(
                f"name mismatch: expected {result['expectedName']!r}, got {current_name!r}"
            )
        if not comment.get("ok"):
            errors.append(str(comment.get("error") or "function comment missing"))
        result.update(
            {
                "currentName": current_name,
                "nameOk": name_ok,
                "comment": comment,
                "ok": name_ok and bool(comment.get("ok")),
                "status": "passed" if name_ok and comment.get("ok") else "failed",
                **({"errors": errors} if errors else {}),
            }
        )
        result.pop("_fragment", None)
        result.pop("_fragmentSource", None)

    global_results: list[dict[str, Any]] = []
    for index, item in enumerate(globals_values):
        if not isinstance(item, dict):
            global_results.append(
                {
                    "index": index,
                    "status": "failed",
                    "ok": False,
                    "errors": ["globals item must be an object"],
                }
            )
            continue
        expected = expected_name(item)
        if not expected:
            global_results.append(
                {
                    "index": index,
                    "address": item.get("address"),
                    "status": "skipped",
                    "ok": None,
                    "reason": "no newName/new_name",
                }
            )
            continue
        try:
            address = hex_address(item.get("address"))
        except AuditError as error:
            global_results.append(
                {
                    "index": index,
                    "address": item.get("address"),
                    "expectedName": expected,
                    "status": "failed",
                    "ok": False,
                    "errors": [str(error)],
                }
            )
            continue
        result = _global_name(client, address, expected)
        result.update(
            {
                "index": index,
                "status": "passed" if result.get("ok") else "failed",
            }
        )
        global_results.append(result)

    idb_save = audit_idb_save(record)
    function_checked = [
        value for value in function_results if value.get("status") in ("passed", "failed")
    ]
    global_checked = [
        value for value in global_results if value.get("status") in ("passed", "failed")
    ]
    all_checks = function_checked + global_checked
    idb_failed = idb_save.get("status") == "failed"
    overall_ok = (
        bool(all_checks)
        and all(value.get("ok") is True for value in all_checks)
        and not idb_failed
    )
    summary = {
        "functions": len(function_results),
        "functionsChecked": len(function_checked),
        "functionsPassed": sum(value.get("status") == "passed" for value in function_checked),
        "functionsFailed": sum(value.get("status") == "failed" for value in function_checked),
        "functionsSkipped": sum(
            value.get("status") == "skipped" for value in function_results
        ),
        "globals": len(global_results),
        "globalsChecked": len(global_checked),
        "globalsPassed": sum(value.get("status") == "passed" for value in global_checked),
        "globalsFailed": sum(value.get("status") == "failed" for value in global_checked),
        "globalsSkipped": sum(
            value.get("status") == "skipped" for value in global_results
        ),
        "idbSave": idb_save.get("status"),
    }
    return {
        "schema": SCHEMA,
        "record": str(record_path),
        "port": port,
        "dryRun": dry_run,
        "readOnly": True,
        "ok": overall_ok,
        "summary": summary,
        "functions": function_results,
        "globals": global_results,
        "idbSave": idb_save,
    }


def load_record(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except OSError as error:
        raise AuditError(f"cannot read record: {error}") from error
    except json.JSONDecodeError as error:
        raise AuditError(f"invalid record JSON: {error}") from error
    if not isinstance(value, dict):
        raise AuditError("rename record root must be an object")
    return value


def print_human(report: dict[str, Any]) -> None:
    print(
        f"record: {report['record']}\n"
        f"port: {report['port']}  read-only: yes  dry-run: "
        f"{'yes' if report['dryRun'] else 'no'}"
    )
    for row in report["functions"]:
        if row.get("status") == "skipped":
            print(f"[SKIP] function {row.get('address')}: {row.get('reason')}")
            continue
        errors = "; ".join(row.get("errors", []))
        print(
            f"[{row.get('status', 'failed').upper()}] function {row.get('address')} "
            f"name={row.get('currentName')!r}"
            + (f" ({errors})" if errors else "")
        )
    for row in report["globals"]:
        if row.get("status") == "skipped":
            print(f"[SKIP] global {row.get('address')}: {row.get('reason')}")
            continue
        errors = "; ".join(row.get("errors", []))
        print(
            f"[{row.get('status', 'failed').upper()}] global {row.get('address')} "
            f"name={row.get('currentName')!r}"
            + (f" ({errors})" if errors else "")
        )
    idb_save = report["idbSave"]
    print(f"[IDB SAVE] {idb_save.get('status')} field={idb_save.get('field')}")
    print(
        f"result: {'PASS' if report['ok'] else 'FAIL'} "
        f"functions={report['summary']['functionsPassed']}/"
        f"{report['summary']['functionsChecked']} "
        f"globals={report['summary']['globalsPassed']}/"
        f"{report['summary']['globalsChecked']}"
    )


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("record", type=Path, help="project-side rename record JSON")
    parser.add_argument("--port", type=int, required=True, help="IDA MCP HTTP port")
    parser.add_argument("--timeout", type=float, default=30)
    parser.add_argument(
        "--comment-contains",
        help="fragment required in every checked function comment",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="label this planned run; IDA access remains read-only either way",
    )
    parser.add_argument("--json", action="store_true", help="emit JSON only")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        record = load_record(args.record)
        client = McpHttp(f"http://127.0.0.1:{args.port}/mcp", args.timeout)
        report = audit_record(
            client,
            record,
            record_path=args.record,
            port=args.port,
            dry_run=args.dry_run,
            comment_fragment=args.comment_contains,
        )
    except (AuditError, RuntimeError) as error:
        if args.json:
            print(
                json.dumps(
                    {
                        "schema": SCHEMA,
                        "record": str(args.record),
                        "port": args.port,
                        "dryRun": args.dry_run,
                        "readOnly": True,
                        "ok": False,
                        "error": str(error),
                    },
                    ensure_ascii=False,
                    indent=2,
                )
            )
        else:
            print(f"error: {error}", file=sys.stderr)
        return 2
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print_human(report)
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

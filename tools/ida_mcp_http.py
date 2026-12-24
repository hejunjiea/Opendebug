#!/usr/bin/env python3
"""Call an IDA MCP HTTP server while retaining its session identifier."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any


BATCH_SCHEMA = "odebug-ida-function-batch-v1"
TRANSIENT_HTTP_STATUSES = {408, 425, 429, 500, 502, 503, 504}


class BatchConfigError(ValueError):
    """Raised when a multi-instance query configuration is invalid."""


class _TransientMcpError(RuntimeError):
    """Internal marker for a request that is safe to retry."""


class McpHttp:
    def __init__(
        self,
        endpoint: str,
        timeout: float,
        *,
        retries: int = 0,
        retry_backoff: float = 0.25,
    ):
        if timeout <= 0:
            raise ValueError("timeout must be greater than zero")
        if retries < 0:
            raise ValueError("retries must be zero or greater")
        if retry_backoff < 0:
            raise ValueError("retry_backoff must be zero or greater")
        self.endpoint = endpoint.rstrip("/")
        self.timeout = timeout
        self.retries = retries
        self.retry_backoff = retry_backoff
        self.session_id: str | None = None
        self.request_id = 0
        self.protocol_version = "2025-03-26"
        self.initialized = False

    def _post(self, payload: dict, *, initialize: bool = False) -> dict:
        last_error: _TransientMcpError | None = None
        for attempt in range(self.retries + 1):
            attempt_payload = payload
            if attempt:
                attempt_payload = dict(payload)
                if "id" in attempt_payload:
                    self.request_id += 1
                    attempt_payload["id"] = self.request_id
            try:
                return self._post_once(attempt_payload, initialize=initialize)
            except _TransientMcpError as error:
                last_error = error
                if attempt >= self.retries:
                    break
                if self.retry_backoff:
                    time.sleep(self.retry_backoff * (2 ** attempt))
        attempts = self.retries + 1
        raise RuntimeError(f"{last_error}; retries exhausted after {attempts} attempts")

    def _post_once(self, payload: dict, *, initialize: bool = False) -> dict:
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if self.session_id:
            headers["Mcp-Session-Id"] = self.session_id
        if self.initialized:
            headers["MCP-Protocol-Version"] = self.protocol_version
        request = urllib.request.Request(
            self.endpoint, data=json.dumps(payload).encode("utf-8"),
            headers=headers, method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                if initialize:
                    self.session_id = response.headers.get("Mcp-Session-Id")
                body = response.read().decode("utf-8")
        except urllib.error.HTTPError as error:
            message = f"MCP HTTP request failed: HTTP {error.code} {error.reason}"
            error.close()
            if error.code in TRANSIENT_HTTP_STATUSES:
                raise _TransientMcpError(message) from error
            raise RuntimeError(message) from error
        except (OSError, urllib.error.URLError) as error:
            raise _TransientMcpError(f"MCP HTTP request failed: {error}") from error
        if not body.strip():
            return {}
        request_id = payload.get("id")
        if request_id is None and body.strip().lower() == "accepted":
            return {}
        events = [body]
        if body.lstrip().startswith(("event:", "data:")):
            events = [
                "\n".join(
                    line[5:].lstrip() for line in chunk.splitlines()
                    if line.startswith("data:")
                )
                for chunk in body.replace("\r\n", "\n").split("\n\n")
            ]
        for event in reversed(events):
            if not event.strip():
                continue
            try:
                result = json.loads(event)
            except json.JSONDecodeError:
                continue
            if not isinstance(result, dict):
                continue
            if request_id is not None and result.get("id") == request_id:
                return result
        if request_id is None:
            # JSON-RPC notifications do not have a response ID. The caller does
            # not consume this return value, so any valid non-empty notification
            # acknowledgement may be ignored.
            return {}
        observed_ids = []
        for event in events:
            try:
                candidate = json.loads(event)
            except json.JSONDecodeError:
                continue
            if isinstance(candidate, dict) and "id" in candidate:
                observed_ids.append(candidate.get("id"))
        raise RuntimeError(
            "MCP returned no response for request id "
            f"{request_id}; observed ids={observed_ids!r}"
        )

    def initialize(self) -> dict:
        if self.initialized:
            return {}
        self.request_id += 1
        result = self._post(
            {
                "jsonrpc": "2.0",
                "id": self.request_id,
                "method": "initialize",
                "params": {
                    "protocolVersion": self.protocol_version,
                    "capabilities": {},
                    "clientInfo": {
                        "name": "odebug-ida-mcp-http",
                        "version": "1.0",
                    },
                },
            },
            initialize=True,
        )
        error = result.get("error")
        if error:
            raise RuntimeError(f"MCP initialize failed: {json.dumps(error, ensure_ascii=False)}")
        negotiated = result.get("result", {}).get("protocolVersion")
        if isinstance(negotiated, str) and negotiated:
            self.protocol_version = negotiated
        self.initialized = True
        self._post({"jsonrpc": "2.0", "method": "notifications/initialized", "params": {}})
        return result

    def call(self, name: str, arguments: dict) -> dict:
        self.initialize()
        self.request_id += 1
        result = self._post(
            {
                "jsonrpc": "2.0",
                "id": self.request_id,
                "method": "tools/call",
                "params": {"name": name, "arguments": arguments},
            }
        )
        error = result.get("error")
        if error:
            raise RuntimeError(f"MCP tools/call failed: {json.dumps(error, ensure_ascii=False)}")
        return result

    def list_tools(self) -> dict:
        self.initialize()
        self.request_id += 1
        result = self._post(
            {
                "jsonrpc": "2.0",
                "id": self.request_id,
                "method": "tools/list",
                "params": {},
            }
        )
        error = result.get("error")
        if error:
            raise RuntimeError(
                f"MCP tools/list failed: {json.dumps(error, ensure_ascii=False)}"
            )
        return result


def _positive_number(value: Any, field: str) -> float:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value <= 0:
        raise BatchConfigError(f"{field} must be a number greater than zero")
    return float(value)


def _nonnegative_int(value: Any, field: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise BatchConfigError(f"{field} must be an integer zero or greater")
    return value


def _function_queries(value: Any, field: str) -> list[str]:
    if not isinstance(value, list) or not value:
        raise BatchConfigError(f"{field} must be a non-empty array")
    queries: list[str] = []
    for index, item in enumerate(value):
        if not isinstance(item, str) or not item.strip():
            raise BatchConfigError(f"{field}[{index}] must be a non-empty string")
        queries.append(item.strip())
    return queries


def _instance_endpoint(item: dict[str, Any], label: str) -> str:
    endpoint = item.get("endpoint")
    if endpoint is not None:
        if not isinstance(endpoint, str) or not endpoint.strip():
            raise BatchConfigError(f"instance {label!r} endpoint must be a non-empty string")
        endpoint = endpoint.strip().rstrip("/")
        parsed = urllib.parse.urlparse(endpoint)
        if parsed.scheme not in {"http", "https"} or not parsed.netloc:
            raise BatchConfigError(
                f"instance {label!r} endpoint must be an absolute HTTP(S) URL"
            )
        return endpoint

    port = item.get("port")
    if isinstance(port, bool) or not isinstance(port, int) or not 1 <= port <= 65535:
        raise BatchConfigError(
            f"instance {label!r} requires endpoint or a port between 1 and 65535"
        )
    return f"http://127.0.0.1:{port}/mcp"


def normalize_batch_config(config: Any) -> list[dict[str, Any]]:
    """Validate a multi-instance function-query configuration."""
    if not isinstance(config, dict):
        raise BatchConfigError("batch config must be a JSON object")
    instances = config.get("instances")
    if not isinstance(instances, list) or not instances:
        raise BatchConfigError("batch config must contain a non-empty instances array")

    default_timeout = _positive_number(config.get("timeout", 60), "timeout")
    default_retries = _nonnegative_int(config.get("retries", 0), "retries")
    top_level_functions = config.get("functions")
    if top_level_functions is not None:
        top_level_functions = _function_queries(top_level_functions, "functions")

    labels: set[str] = set()
    normalized: list[dict[str, Any]] = []
    for index, item in enumerate(instances):
        field = f"instances[{index}]"
        if not isinstance(item, dict):
            raise BatchConfigError(f"{field} must be an object")
        label = item.get("label")
        if not isinstance(label, str) or not label.strip():
            raise BatchConfigError(f"{field}.label must be a non-empty string")
        label = label.strip()
        if label in labels:
            raise BatchConfigError(f"duplicate instance label: {label}")
        labels.add(label)

        timeout = _positive_number(item.get("timeout", default_timeout), f"{field}.timeout")
        retries = _nonnegative_int(item.get("retries", default_retries), f"{field}.retries")
        queries = item.get("functions", top_level_functions)
        if queries is None:
            raise BatchConfigError(
                f"{field}.functions is required when top-level functions are absent"
            )
        normalized.append(
            {
                "label": label,
                "endpoint": _instance_endpoint(item, label),
                "timeout": timeout,
                "retries": retries,
                "functions": _function_queries(queries, f"{field}.functions"),
            }
        )
    return normalized


def _tool_payload(response: dict[str, Any]) -> Any:
    result = response.get("result")
    if not isinstance(result, dict):
        raise RuntimeError("lookup_funcs: malformed MCP result")
    if result.get("isError"):
        detail = result.get("structuredContent")
        if detail is None:
            detail = result.get("content")
        raise RuntimeError(f"lookup_funcs: MCP reported an error: {detail!r}")
    if "structuredContent" in result:
        return result["structuredContent"]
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
    raise RuntimeError("lookup_funcs: response has no structured or JSON text payload")


def _function_rows(payload: Any) -> list[dict[str, Any]]:
    if isinstance(payload, list):
        rows = payload
    elif isinstance(payload, dict):
        rows = payload.get("results", payload.get("result", payload.get("data")))
    else:
        rows = None
    if not isinstance(rows, list):
        raise RuntimeError("lookup_funcs: expected a results array")
    return [row for row in rows if isinstance(row, dict)]


def _query_text(value: Any) -> str:
    return str(value or "").strip()


def _align_function_rows(queries: list[str], rows: list[dict[str, Any]]) -> dict[str, Any]:
    available = list(rows)
    aligned: list[dict[str, Any]] = []
    returned = 0
    for query in queries:
        match_index = next(
            (
                index
                for index, row in enumerate(available)
                if _query_text(row.get("query")) == query
            ),
            None,
        )
        if match_index is None:
            aligned.append(
                {
                    "query": query,
                    "returned": False,
                    "found": False,
                    "function": None,
                    "row": None,
                    "error": "lookup_funcs returned no row for this query",
                }
            )
            continue
        row = available.pop(match_index)
        returned += 1
        function = row.get("fn")
        aligned.append(
            {
                "query": query,
                "returned": True,
                "found": isinstance(function, dict),
                "function": function if isinstance(function, dict) else None,
                "row": row,
                "error": row.get("error"),
            }
        )
    return {
        "functions": aligned,
        "queriesReturned": returned,
        "queriesMissing": len(queries) - returned,
    }


def _query_instance(instance: dict[str, Any]) -> dict[str, Any]:
    try:
        client = McpHttp(
            instance["endpoint"],
            instance["timeout"],
            retries=instance["retries"],
        )
        response = client.call("lookup_funcs", {"queries": instance["functions"]})
        aligned = _align_function_rows(
            instance["functions"],
            _function_rows(_tool_payload(response)),
        )
        return {
            "label": instance["label"],
            "endpoint": instance["endpoint"],
            "timeout": instance["timeout"],
            "retries": instance["retries"],
            "ok": aligned["queriesMissing"] == 0,
            "responseRequestId": response.get("id"),
            "functions": aligned["functions"],
            "queriesReturned": aligned["queriesReturned"],
            "queriesMissing": aligned["queriesMissing"],
            "error": None if aligned["queriesMissing"] == 0 else "one or more queries had no result row",
        }
    except (RuntimeError, ValueError) as error:
        return {
            "label": instance["label"],
            "endpoint": instance["endpoint"],
            "timeout": instance["timeout"],
            "retries": instance["retries"],
            "ok": False,
            "responseRequestId": None,
            "functions": [],
            "queriesReturned": 0,
            "queriesMissing": len(instance["functions"]),
            "error": str(error),
        }


def _summary(instances: list[dict[str, Any]], *, dry_run: bool) -> dict[str, int]:
    queries_requested = sum(len(item["functions"]) for item in instances)
    if dry_run:
        return {
            "instancesPlanned": len(instances),
            "queriesPlanned": queries_requested,
        }
    return {
        "instancesChecked": len(instances),
        "instancesSucceeded": sum(1 for item in instances if item["ok"]),
        "instancesFailed": sum(1 for item in instances if not item["ok"]),
        "queriesRequested": queries_requested,
        "queriesReturned": sum(item["queriesReturned"] for item in instances),
        "queriesMissing": sum(item["queriesMissing"] for item in instances),
    }


def run_batch(
    config: Any,
    *,
    dry_run: bool = False,
    workers: int | None = None,
) -> dict[str, Any]:
    """Query ``lookup_funcs`` concurrently on labeled IDA MCP instances."""
    instances = normalize_batch_config(config)
    if workers is not None:
        workers = _nonnegative_int(workers, "workers")
        if workers == 0:
            raise BatchConfigError("workers must be greater than zero")
        worker_count = workers
    else:
        worker_count = min(32, len(instances))

    if dry_run:
        planned = [
            {
                "label": item["label"],
                "endpoint": item["endpoint"],
                "timeout": item["timeout"],
                "retries": item["retries"],
                "ok": True,
                "functions": [
                    {"query": query, "status": "planned"}
                    for query in item["functions"]
                ],
            }
            for item in instances
        ]
        return {
            "schema": BATCH_SCHEMA,
            "readOnly": True,
            "dryRun": True,
            "tool": "lookup_funcs",
            "ok": True,
            "summary": _summary(planned, dry_run=True),
            "instances": planned,
        }

    results: list[dict[str, Any] | None] = [None] * len(instances)
    with ThreadPoolExecutor(max_workers=worker_count) as executor:
        futures = {
            executor.submit(_query_instance, instance): index
            for index, instance in enumerate(instances)
        }
        for future in as_completed(futures):
            results[futures[future]] = future.result()
    completed = [result for result in results if result is not None]
    return {
        "schema": BATCH_SCHEMA,
        "readOnly": True,
        "dryRun": False,
        "tool": "lookup_funcs",
        "ok": all(item["ok"] for item in completed),
        "summary": _summary(completed, dry_run=False),
        "instances": completed,
    }


def _load_batch_config(path: Path) -> dict[str, Any]:
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
    except OSError as error:
        raise BatchConfigError(f"cannot read batch config {path}: {error}") from error
    except json.JSONDecodeError as error:
        raise BatchConfigError(f"invalid JSON in batch config {path}: {error}") from error
    if not isinstance(config, dict):
        raise BatchConfigError("batch config must be a JSON object")
    return config


def _apply_cli_overrides(
    config: dict[str, Any],
    *,
    timeout: float | None,
    retries: int | None,
) -> dict[str, Any]:
    updated = dict(config)
    if timeout is not None:
        updated["timeout"] = timeout
    if retries is not None:
        updated["retries"] = retries
    return updated


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tool", nargs="?")
    parser.add_argument("arguments", nargs="?", default="{}", help="JSON object")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--timeout", type=float)
    parser.add_argument("--retries", type=int)
    parser.add_argument("--config", type=Path, help="multi-instance batch config JSON")
    parser.add_argument("--workers", type=int, help="maximum concurrent IDA instances")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="validate and print a batch plan without contacting IDA",
    )
    parser.add_argument("--out", type=Path, help="also write batch report JSON to this path")
    parser.add_argument("--list-tools", action="store_true")
    args = parser.parse_args(argv)
    if args.config:
        try:
            if args.tool or args.list_tools:
                raise BatchConfigError("--config cannot be combined with a tool or --list-tools")
            config = _load_batch_config(args.config)
            config = _apply_cli_overrides(
                config,
                timeout=args.timeout,
                retries=args.retries,
            )
            report = run_batch(
                config,
                dry_run=args.dry_run,
                workers=args.workers,
            )
            output = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
            if args.out:
                args.out.parent.mkdir(parents=True, exist_ok=True)
                args.out.write_text(output, encoding="utf-8")
        except (BatchConfigError, RuntimeError) as error:
            print(f"error: {error}", file=sys.stderr)
            return 2
        print(output, end="")
        return 0 if report["ok"] else 1
    if args.dry_run or args.out or args.workers is not None:
        print("error: --dry-run, --out and --workers require --config", file=sys.stderr)
        return 2
    try:
        client = McpHttp(
            f"http://127.0.0.1:{args.port}/mcp",
            args.timeout if args.timeout is not None else 60,
            retries=args.retries if args.retries is not None else 0,
        )
        if args.list_tools:
            if args.tool:
                raise ValueError("--list-tools does not accept a tool name")
            result = client.list_tools()
        else:
            if not args.tool:
                raise ValueError("tool is required unless --list-tools is used")
            arguments = json.loads(args.arguments)
            if not isinstance(arguments, dict):
                raise ValueError("tool arguments must be a JSON object")
            result = client.call(args.tool, arguments)
    except (ValueError, RuntimeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

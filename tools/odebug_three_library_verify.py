#!/usr/bin/env python3
"""Verify original/replica module exclusivity through ODebug 4322 AUTH.

The verifier intentionally treats every transport or parse ambiguity as a
failure. A response is accepted only after the protocol end marker arrives
inside the configured timeout.
"""

from __future__ import annotations

import argparse
import json
import math
import re
import socket
import sys
import time
from collections.abc import Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable


PORT = 4322
SCHEMA = "odebug-three-library-verify-v1"
END_MARKER = b"__ODEBUG_END__"
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
READ_CHUNK_BYTES = 65536

SAFE_STATE_RE = re.compile(r"(?m)^\s*当前:\s*(存在|不存在)\s*⇒")
JBROOT_RE = re.compile(r"(?m)^jbroot:\s*(\S+)\s*$")
MODULE_HEADER_RE = re.compile(r"^\s*pid=(\d+)\s+镜像数=(\d+)\s*$")
MODULE_ROW_RE = re.compile(
    r"^\s*(\d+)\s+(0x[0-9a-fA-F]+)\s+(.+?)\s*$"
)
NO_MODULE_RE = re.compile(r"^\s*（没有匹配\s+.*\s+的镜像）\s*$")


class VerifyError(ValueError):
    """A deterministic verification failure."""


@dataclass(frozen=True)
class HostSpec:
    name: str
    pid: int
    original_module: str
    replica_module: str


@dataclass(frozen=True)
class ModuleSnapshot:
    pid: int
    image_count: int
    matches: tuple[dict[str, Any], ...]


@dataclass(frozen=True)
class SafeSnapshot:
    safe_mode: bool
    marker_state: str
    jbroot: str | None


QueryFunction = Callable[[str, str, str, float], str]


def parse_host_spec(value: str) -> HostSpec:
    """Parse NAME,PID,ORIGINAL-MODULE,REPLICA-MODULE."""
    if not isinstance(value, str):
        raise VerifyError("host spec must be text")
    parts = [part.strip() for part in value.split(",")]
    if len(parts) != 4:
        raise VerifyError(
            "host spec must be NAME,PID,ORIGINAL-MODULE,REPLICA-MODULE"
        )
    name, pid_text, original_module, replica_module = parts
    if not name:
        raise VerifyError("host spec name cannot be empty")
    if not re.fullmatch(r"[1-9]\d*", pid_text):
        raise VerifyError("host spec pid must be a positive decimal integer")
    for label, module in (
        ("original module", original_module),
        ("replica module", replica_module),
    ):
        if not module:
            raise VerifyError(f"host spec {label} cannot be empty")
        if any(character.isspace() for character in module):
            raise VerifyError(
                f"host spec {label} cannot contain whitespace"
            )
    if original_module == replica_module:
        raise VerifyError(
            "original and replica module needles must be different"
        )
    return HostSpec(
        name=name,
        pid=int(pid_text),
        original_module=original_module,
        replica_module=replica_module,
    )


def parse_safe_status(text: str) -> SafeSnapshot:
    """Require exactly one explicit safe-mode marker state."""
    if not isinstance(text, str):
        raise VerifyError("safe status response must be text")
    states = SAFE_STATE_RE.findall(text)
    if len(states) != 1:
        raise VerifyError(
            "safe status must contain exactly one 当前 存在/不存在 marker line"
        )
    marker_state = states[0]
    jbroot_matches = JBROOT_RE.findall(text)
    if len(jbroot_matches) > 1:
        raise VerifyError("safe status contains multiple jbroot lines")
    return SafeSnapshot(
        safe_mode=marker_state == "存在",
        marker_state=marker_state,
        jbroot=jbroot_matches[0] if jbroot_matches else None,
    )


def parse_module_response(
    text: str,
    expected_pid: int,
    needle: str,
) -> ModuleSnapshot:
    """Strictly parse `!re module PID NEEDLE` output for one PID."""
    if expected_pid <= 0:
        raise VerifyError("expected pid must be positive")
    if not needle or any(character.isspace() for character in needle):
        raise VerifyError("module needle must be non-empty without whitespace")
    if not isinstance(text, str):
        raise VerifyError("module response must be text")

    marker = "[re.module]"
    marker_count = text.count(marker)
    if marker_count != 1:
        raise VerifyError(
            f"module response must contain exactly one {marker} marker"
        )
    body = text.split(marker, 1)[1]

    header: tuple[int, int] | None = None
    matches: list[dict[str, Any]] = []
    no_match_lines = 0
    seen_indexes: set[int] = set()

    for raw_line in body.splitlines():
        line = raw_line.strip()
        if not line:
            continue

        match = MODULE_HEADER_RE.fullmatch(line)
        if match is not None:
            if header is not None:
                raise VerifyError("module response contains multiple pid headers")
            header = (int(match.group(1)), int(match.group(2)))
            continue

        if NO_MODULE_RE.fullmatch(line):
            no_match_lines += 1
            continue

        match = MODULE_ROW_RE.fullmatch(line)
        if match is not None:
            index = int(match.group(1))
            if index in seen_indexes:
                raise VerifyError(
                    f"module response repeats image index {index}"
                )
            seen_indexes.add(index)
            matches.append(
                {
                    "index": index,
                    "address": match.group(2).lower(),
                    "path": match.group(3),
                }
            )
            continue

        raise VerifyError(f"unexpected module response line: {line!r}")

    if header is None:
        raise VerifyError("module response has no pid/镜像数 header")
    pid, image_count = header
    if pid != expected_pid:
        raise VerifyError(
            f"module response pid={pid} did not match requested pid={expected_pid}"
        )
    if image_count <= 0:
        raise VerifyError("module response image count must be positive")

    for item in matches:
        if item["index"] >= image_count:
            raise VerifyError(
                f"module image index {item['index']} exceeds count {image_count}"
            )
        if needle.casefold() not in item["path"].casefold():
            raise VerifyError(
                "module match path does not contain the requested needle"
            )

    if not matches:
        if no_match_lines != 1:
            raise VerifyError(
                "zero matches require exactly one explicit no-match line"
            )
    elif no_match_lines:
        raise VerifyError(
            "module response cannot contain both matches and a no-match line"
        )

    # odebugd prints at most 600 filtered rows. At the boundary, a larger
    # image table cannot prove that all matches were included.
    if len(matches) == 600 and image_count > 600:
        raise VerifyError(
            "module response may be truncated at the 600-row display limit"
        )

    return ModuleSnapshot(
        pid=pid,
        image_count=image_count,
        matches=tuple(matches),
    )


def classify_module_counts(original_count: int, replica_count: int) -> str:
    if original_count < 0 or replica_count < 0:
        raise VerifyError("module counts cannot be negative")
    if original_count and replica_count:
        return "mixed"
    if original_count:
        return "original-only"
    if replica_count:
        return "replica-only"
    return "missing"


def _complete_marker_payload(data: bytes) -> str | None:
    search_from = 0
    while True:
        marker_at = data.find(END_MARKER, search_from)
        if marker_at < 0:
            return None
        suffix_at = marker_at + len(END_MARKER)
        suffix = data[suffix_at:]
        if not suffix:
            return None
        if suffix.startswith(b"\r\n") or suffix.startswith(b"\n"):
            try:
                return data[:marker_at].decode("utf-8")
            except UnicodeDecodeError as error:
                raise VerifyError(
                    f"protocol response is not valid UTF-8: {error}"
                ) from error
        search_from = suffix_at


def query_command(
    host: str,
    token: str,
    command: str,
    timeout: float,
) -> str:
    """Run one 4322 AUTH command and require __ODEBUG_END__."""
    if not host:
        raise VerifyError("host cannot be empty")
    if not token:
        raise VerifyError("token cannot be empty")
    if "\n" in token or "\r" in token or any(
        character.isspace() for character in token
    ):
        raise VerifyError("token cannot contain whitespace or newlines")
    if not command or "\n" in command or "\r" in command:
        raise VerifyError("command must be one non-empty line")
    if not math.isfinite(timeout) or timeout <= 0:
        raise VerifyError("timeout must be a positive finite number")

    deadline = time.monotonic() + timeout
    remaining = max(0.001, deadline - time.monotonic())
    try:
        sock = socket.create_connection(
            (host, PORT),
            timeout=min(remaining, timeout),
        )
    except OSError as error:
        raise VerifyError(f"connect failed: {error}") from error

    try:
        sock.sendall(f"AUTH {token} {command}\n".encode("utf-8"))
        data = bytearray()
        while True:
            payload = _complete_marker_payload(bytes(data))
            if payload is not None:
                return payload
            if len(data) > MAX_RESPONSE_BYTES:
                raise VerifyError(
                    f"response exceeded {MAX_RESPONSE_BYTES} bytes"
                )

            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise VerifyError(
                    "timed out before the __ODEBUG_END__ marker"
                )
            sock.settimeout(min(0.25, remaining))
            try:
                chunk = sock.recv(READ_CHUNK_BYTES)
            except socket.timeout:
                continue
            except OSError as error:
                raise VerifyError(f"receive failed: {error}") from error
            if not chunk:
                raise VerifyError(
                    "connection closed before the __ODEBUG_END__ marker"
                )
            data.extend(chunk)
    finally:
        sock.close()


def _query_error_text(error: Exception) -> str:
    return str(error) or error.__class__.__name__


def _snapshot_json(snapshot: ModuleSnapshot) -> dict[str, Any]:
    return {
        "count": len(snapshot.matches),
        "image_count": snapshot.image_count,
        "matches": list(snapshot.matches),
        "pid": snapshot.pid,
    }


def run_verification(
    host: str,
    token: str,
    specs: list[HostSpec],
    timeout: float,
    *,
    query: QueryFunction = query_command,
    original_only_specs: Sequence[HostSpec] = (),
) -> dict[str, Any]:
    """Query one daemon and return a deterministic report."""
    if not specs:
        raise VerifyError("at least one host spec is required")
    all_specs = [*specs, *original_only_specs]
    if len({spec.name for spec in all_specs}) != len(all_specs):
        raise VerifyError("host spec names must be unique")
    paired_pids = {spec.pid for spec in specs}
    if any(spec.pid not in paired_pids for spec in original_only_specs):
        raise VerifyError("original-only host specs must share a paired PID")
    for spec in all_specs:
        if not spec.name or spec.pid <= 0:
            raise VerifyError("host spec name and positive pid are required")
        for label, module in (
            ("original module", spec.original_module),
            ("replica module", spec.replica_module),
        ):
            if not module or any(character.isspace() for character in module):
                raise VerifyError(
                    f"host spec {label} must be non-empty without whitespace"
                )
        if spec.original_module == spec.replica_module:
            raise VerifyError(
                "original and replica module needles must be different"
            )
    if not math.isfinite(timeout) or timeout <= 0:
        raise VerifyError("timeout must be a positive finite number")

    cache: dict[str, str] = {}

    def cached_query(command: str) -> str:
        if command not in cache:
            cache[command] = query(host, token, command, timeout)
        return cache[command]

    report_errors: list[str] = []
    safe_json: dict[str, Any] = {
        "ok": False,
        "safe_mode": None,
        "marker_state": None,
        "jbroot": None,
        "errors": [],
    }
    try:
        safe_json_raw = cached_query("!safe status")
        safe_snapshot = parse_safe_status(safe_json_raw)
        safe_json = {
            "ok": not safe_snapshot.safe_mode,
            "safe_mode": safe_snapshot.safe_mode,
            "marker_state": safe_snapshot.marker_state,
            "jbroot": safe_snapshot.jbroot,
            "errors": (
                ["safe mode marker is active"]
                if safe_snapshot.safe_mode
                else []
            ),
        }
    except Exception as error:  # fail closed with structured evidence
        safe_json["errors"] = [_query_error_text(error)]
        report_errors.extend(f"safe: {message}" for message in safe_json["errors"])
    if safe_json["safe_mode"] is True:
        report_errors.append("safe: safe mode marker is active")

    def collect_target(spec: HostSpec) -> dict[str, Any]:
        target_errors: list[str] = []
        original_json: dict[str, Any] | None = None
        replica_json: dict[str, Any] | None = None
        original_snapshot: ModuleSnapshot | None = None
        replica_snapshot: ModuleSnapshot | None = None

        try:
            original_snapshot = parse_module_response(
                cached_query(
                    f"!re module {spec.pid} {spec.original_module}"
                ),
                spec.pid,
                spec.original_module,
            )
            original_json = _snapshot_json(original_snapshot)
        except Exception as error:
            target_errors.append(
                f"original: {_query_error_text(error)}"
            )

        try:
            replica_snapshot = parse_module_response(
                cached_query(
                    f"!re module {spec.pid} {spec.replica_module}"
                ),
                spec.pid,
                spec.replica_module,
            )
            replica_json = _snapshot_json(replica_snapshot)
        except Exception as error:
            target_errors.append(
                f"replica: {_query_error_text(error)}"
            )

        classification = "error"
        if original_snapshot is not None and replica_snapshot is not None:
            if original_snapshot.image_count != replica_snapshot.image_count:
                target_errors.append(
                    "image count changed between original and replica queries"
                )
            else:
                classification = classify_module_counts(
                    len(original_snapshot.matches),
                    len(replica_snapshot.matches),
                )

        return {
            "classification": classification,
            "errors": target_errors,
            "name": spec.name,
            "original": {
                "needle": spec.original_module,
                "result": original_json,
            },
            "pid": spec.pid,
            "replica": {
                "needle": spec.replica_module,
                "result": replica_json,
            },
        }

    targets = [collect_target(spec) for spec in specs]
    classifications = [target["classification"] for target in targets]
    unique_classifications = sorted(set(classifications))
    target_errors_exist = any(target["errors"] for target in targets)
    pure_mode: str | None = None
    if (
        len(unique_classifications) == 1
        and unique_classifications[0] in {"original-only", "replica-only"}
        and not target_errors_exist
    ):
        pure_mode = "original" if unique_classifications[0] == "original-only" else "replica"

    if safe_json["safe_mode"] is not False:
        report_errors.append("safe-mode state is not a verified inactive marker")
    if target_errors_exist:
        report_errors.append("one or more target queries failed")
    if any(
        classification in {"mixed", "missing", "error"}
        for classification in classifications
    ):
        report_errors.append("mixed, missing, or error target detected")
    if pure_mode is None:
        report_errors.append(
            "all targets must agree on original-only or replica-only"
        )

    original_only_targets = []
    for spec in original_only_specs:
        target = collect_target(spec)
        expected_original_count = {"original": 1, "replica": 0}.get(pure_mode)
        if expected_original_count is None:
            target["errors"].append("paired targets did not establish a mode")
        expected_counts = {"original": expected_original_count, "replica": 0}
        for role, expected_count in expected_counts.items():
            module = target[role]
            result = module["result"]
            if result is None:
                continue
            if any(
                Path(match["path"]).name != module["needle"]
                for match in result["matches"]
            ):
                target["errors"].append(f"{role}: module basename did not match exactly")
            if expected_count is not None and result["count"] != expected_count:
                target["errors"].append(
                    f"{role}: expected {expected_count} images, found {result['count']}"
                )
        target["expected_counts"] = expected_counts
        original_only_targets.append(target)
        report_errors.extend(f"{spec.name}: {error}" for error in target["errors"])

    report = {
        "errors": report_errors,
        "host": host,
        "mode": pure_mode,
        "port": PORT,
        "safe": safe_json,
        "schema": SCHEMA,
        "status": "pass" if not report_errors else "fail",
        "targets": targets,
        "timeout_seconds": timeout,
    }
    if original_only_targets:
        report["original_only_targets"] = original_only_targets
    return report


def _load_token(path_text: str) -> str:
    path = Path(path_text)
    try:
        token = path.read_text(encoding="utf-8").strip()
    except OSError as error:
        raise VerifyError(f"cannot read token file: {error}") from error
    if not token:
        raise VerifyError("token file is empty")
    if any(character.isspace() for character in token):
        raise VerifyError("token cannot contain whitespace")
    return token


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Verify original/replica library exclusivity via ODebug 4322."
    )
    parser.add_argument("--host", required=True, help="odebugd host or IP")
    parser.add_argument(
        "--token-file",
        required=True,
        help="file containing the 4322 AUTH token",
    )
    parser.add_argument(
        "--host-spec",
        action="append",
        required=True,
        metavar="NAME,PID,ORIGINAL-MODULE,REPLICA-MODULE",
        help="repeat once per process to verify",
    )
    parser.add_argument(
        "--original-only-host-spec",
        action="append",
        default=[],
        metavar="NAME,PID,ORIGINAL-MODULE,LEGACY-REPLICA-MODULE",
        help="require the original module only in original mode and the legacy replica absent in both modes",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=5.0,
        help="per-command timeout in seconds (default: 5)",
    )
    return parser.parse_args(argv)


def render_json(report: dict[str, Any]) -> str:
    """Render stable machine-readable JSON."""
    return json.dumps(
        report,
        ensure_ascii=False,
        indent=2,
        sort_keys=True,
    ) + "\n"


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        token = _load_token(args.token_file)
        specs = [parse_host_spec(value) for value in args.host_spec]
        report = run_verification(
            args.host,
            token,
            specs,
            args.timeout,
            original_only_specs=[
                parse_host_spec(value) for value in args.original_only_host_spec
            ],
        )
    except Exception as error:
        report = {
            "errors": [_query_error_text(error)],
            "host": args.host,
            "mode": None,
            "port": PORT,
            "safe": {
                "ok": False,
                "safe_mode": None,
                "marker_state": None,
                "jbroot": None,
                "errors": [_query_error_text(error)],
            },
            "schema": SCHEMA,
            "status": "fail",
            "targets": [],
            "timeout_seconds": args.timeout,
        }
    sys.stdout.write(render_json(report))
    return 0 if report["status"] == "pass" else 1


if __name__ == "__main__":
    raise SystemExit(main())

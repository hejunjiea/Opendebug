#!/usr/bin/env python3
"""执行一组有界 OpenDebug C 函数探针，并保存严格的清理结果。"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path
from typing import Any

from odebug_re_run import command_reply_is_error, send_command
from odebug_trace_probe import validate_target
from odebug_re_run import token_from_args


GROUP_RE = re.compile(r"\b(?:active)?group=(\d+)\b", re.IGNORECASE)
MODULE_RE = re.compile(r"^[^\s]+$")
OFFSET_RE = re.compile(r"^0x[0-9A-Fa-f]+$")
UUID_RE = re.compile(
    r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-"
    r"[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"
)
SHA256_RE = re.compile(r"^[0-9A-Fa-f]{64}$")


def require_reply(
    host: str,
    port: int,
    token: str,
    command: str,
    transcript: list[dict[str, str]],
    *,
    timeout: float,
    idle_timeout: float,
) -> str:
    reply = send_command(
        host, port, token, command, timeout, idle_timeout, retry_seconds=0
    )
    transcript.append({"command": command, "reply": reply})
    if command_reply_is_error(command, reply):
        raise ValueError(f"OpenDebug rejected {command!r}: {reply.strip()}")
    if not reply.strip():
        raise ValueError(f"OpenDebug returned an empty reply for {command!r}")
    return reply


def no_active_ctrace(reply: str) -> bool:
    return "无活跃 C trace" in reply or not reply.strip()


def trace_lines(reply: str, group: int) -> list[str]:
    marker = f"group={group}"
    return [
        line for line in reply.splitlines()
        if "[TANCtrace]" in line and marker in line
    ]


def summarize_call_timings(lines: list[str]) -> dict[str, Any]:
    """Pair only complete same-thread calls. Tick subtraction precedes conversion."""
    from collections import defaultdict
    from fractions import Fraction
    pending: dict[tuple[int, int, int], list[dict[str, str]]] = defaultdict(list)
    samples: dict[str, list[Fraction]] = defaultdict(list)
    seen = set()
    counts = {k: 0 for k in ("legacyLines", "invalidLines", "duplicateLines",
                              "orphanLeaves", "invalidPairs", "unclosedEnters")}
    required = {"seq", "event", "slot", "group", "offset", "tid", "tick",
                "timebase_numer", "timebase_denom"}
    for line in lines:
        if "[TANCtrace]" not in line:
            continue
        fields = re.findall(r"\b([A-Za-z_][A-Za-z_0-9]*)=([^\s]+)", line)
        row = dict(fields)
        if not {"tick", "tid", "timebase_numer", "timebase_denom"} <= row.keys():
            counts["legacyLines"] += 1
            continue
        try:
            if not required <= row.keys() or any(sum(k == key for k, _ in fields) != 1 for key in required):
                raise ValueError("missing or duplicate field")
            seq, slot, group, tid, tick, numer, denom = (
                int(row[k], 10) for k in ("seq", "slot", "group", "tid", "tick",
                                         "timebase_numer", "timebase_denom"))
            if min(seq, slot, group, tick) < 0 or min(tid, numer, denom) <= 0:
                raise ValueError("invalid time or identity")
            if row["event"] not in ("enter", "leave") or not OFFSET_RE.fullmatch(row["offset"]):
                raise ValueError("invalid event")
        except (ValueError, KeyError):
            counts["invalidLines"] += 1
            continue
        identity = (group, seq, slot, tid, row["event"])
        if identity in seen:
            counts["duplicateLines"] += 1
            continue
        seen.add(identity)
        key = group, slot, tid
        if row["event"] == "enter":
            pending[key].append(row)
            continue
        if not pending[key]:
            counts["orphanLeaves"] += 1
            continue
        start = pending[key].pop()
        if (start["offset"].lower() != row["offset"].lower()
                or int(start["timebase_numer"]) != numer
                or int(start["timebase_denom"]) != denom
                or int(start["seq"]) >= seq or int(start["tick"]) > tick):
            counts["invalidPairs"] += 1
            continue
        duration = Fraction((tick - int(start["tick"])) * numer, denom * 1_000_000)
        samples[f"group={group} slot={slot} offset={row['offset'].lower()}"].append(duration)
    counts["unclosedEnters"] = sum(len(v) for v in pending.values())
    functions = {key: {"calls": len(v), "totalMs": float(sum(v)), "minMs": float(min(v)),
                       "maxMs": float(max(v)), "meanMs": float(sum(v) / len(v))}
                 for key, v in samples.items()}
    return {"available": bool(functions), "functions": functions, **counts,
            "measurement": "inclusive wall time including tracing overhead; not frame rate"}


def parse_group(reply: str) -> int | None:
    match = GROUP_RE.search(reply)
    return int(match.group(1)) if match else None


def build_add_command(
    module: str,
    arch: str,
    uuid: str,
    sha256: str,
    offsets: list[str],
) -> str:
    return "!re ctrace add {} {} {} {} --ttl 40 {}".format(
        module, arch, uuid, sha256, " ".join(offsets)
    )


def cleanup(
    host: str,
    port: int,
    token: str,
    transcript: list[dict[str, str]],
    result: dict[str, Any],
    *,
    timeout: float,
    idle_timeout: float,
    group: int | None,
    initial_clean: bool,
) -> None:
    """即使前一步失败，也独立尝试 remove、clear 和 final-list。"""
    cleanup_state = result["cleanup"]
    if group is not None:
        try:
            reply = require_reply(
                host, port, token, f"!re ctrace remove {group}",
                transcript, timeout=timeout, idle_timeout=idle_timeout,
            )
            cleanup_state["remove"] = "OK: 已恢复 C trace group=" in reply
        except Exception as error:  # 保留首次错误，同时记录清理错误
            cleanup_state["removeError"] = str(error)
    elif initial_clean:
        cleanup_state["remove"] = None
    if initial_clean or group is not None:
        try:
            reply = require_reply(
                host, port, token, "!re ctrace clear", transcript,
                timeout=timeout, idle_timeout=idle_timeout,
            )
            cleanup_state["clear"] = reply.startswith("OK: 已恢复")
        except Exception as error:
            cleanup_state["clearError"] = str(error)
        try:
            reply = require_reply(
                host, port, token, "!re ctrace list", transcript,
                timeout=timeout, idle_timeout=idle_timeout,
            )
            cleanup_state["finalListEmpty"] = no_active_ctrace(reply)
            cleanup_state["finalList"] = reply
        except Exception as error:
            cleanup_state["finalListError"] = str(error)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=4321, choices=(4321,))
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--token-env", default="ODEBUG_CTRACE_TOKEN")
    parser.add_argument("--module", required=True)
    parser.add_argument("--arch", required=True, choices=("arm64", "arm64e"))
    parser.add_argument("--uuid", required=True)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--offset", action="append", required=True)
    parser.add_argument("--observe-seconds", type=float, default=8.0)
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--idle-timeout", type=float, default=1.5)
    parser.add_argument("--out-dir", type=Path, required=True)
    return parser


def validate_args(args: argparse.Namespace) -> None:
    if not MODULE_RE.fullmatch(args.module):
        raise ValueError("module cannot contain whitespace")
    if not UUID_RE.fullmatch(args.uuid):
        raise ValueError("uuid format is invalid")
    if not SHA256_RE.fullmatch(args.sha256):
        raise ValueError("sha256 must contain 64 hexadecimal characters")
    if not 1.0 <= args.observe_seconds <= 30.0:
        raise ValueError("observe-seconds must be between 1 and 30")
    if args.observe_seconds + 5.0 >= 40.0:
        raise ValueError("observe window must leave TTL cleanup margin")
    if not 1 <= len(args.offset) <= 16:
        raise ValueError("one to sixteen offsets are required")
    if len(set(args.offset)) != len(args.offset):
        raise ValueError("duplicate offsets are not allowed")
    for offset in args.offset:
        if not OFFSET_RE.fullmatch(offset):
            raise ValueError(f"invalid image-relative offset: {offset}")


def main() -> int:
    args = build_parser().parse_args()
    try:
        validate_args(args)
        token = token_from_args(args)
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    args.out_dir.mkdir(parents=True, exist_ok=True)
    transcript: list[dict[str, str]] = []
    result: dict[str, Any] = {
        "schema": "odebug-ctrace-probe-v1",
        "status": "RUNNING",
        "module": args.module,
        "arch": args.arch,
        "uuid": args.uuid,
        "sha256": args.sha256,
        "offsets": args.offset,
        "ttlSeconds": 40,
        "observeSeconds": args.observe_seconds,
        "host": args.host,
        "port": args.port,
        "group": None,
        "commands": [],
        "traceLines": [],
        "cleanup": {
            "remove": None,
            "clear": False,
            "finalListEmpty": False,
        },
    }
    group: int | None = None
    initial_clean = False
    primary_error: str | None = None
    try:
        initial = require_reply(
            args.host, args.port, token, "!re ctrace list", transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        initial_clean = no_active_ctrace(initial)
        if not initial_clean:
            raise ValueError(
                "existing C trace probes detected; refusing to overwrite them"
            )

        add_command = build_add_command(
            args.module, args.arch, args.uuid, args.sha256, args.offset
        )
        add_reply = require_reply(
            args.host, args.port, token, add_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        result["addReply"] = add_reply
        if add_reply.startswith("BLOCKED:"):
            group = parse_group(add_reply)
            result["group"] = group
            raise ValueError(add_reply)
        if not add_reply.startswith("OK: C trace group="):
            raise ValueError("C trace add did not confirm a group")
        group = parse_group(add_reply)
        if group is None:
            raise ValueError("C trace add response has no group id")
        result["group"] = group

        active = require_reply(
            args.host, args.port, token, "!re ctrace list", transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        if parse_group(active) != group:
            raise ValueError("C trace group is not active before observation")
        result["activeBeforeObservation"] = active

        time.sleep(args.observe_seconds)

        active_after = require_reply(
            args.host, args.port, token, "!re ctrace list", transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        if parse_group(active_after) != group:
            raise ValueError("C trace group disappeared during observation")
        result["activeAfterObservation"] = active_after

        log_reply = require_reply(
            args.host, args.port, token, "!re ctrace log 2000", transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        result["traceLog"] = log_reply
        result["traceLines"] = trace_lines(log_reply, group)
        result["callCount"] = len(result["traceLines"])
        result["timing"] = summarize_call_timings(result["traceLines"])
    except Exception as error:
        primary_error = str(error)
    finally:
        cleanup(
            args.host, args.port, token, transcript, result,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
            group=parse_group(result.get("addReply", "")),
            initial_clean=initial_clean,
        )
        result["commands"] = transcript
        cleanup_ok = (
            result["cleanup"]["remove"] is not False
            and result["cleanup"]["clear"] is True
            and result["cleanup"]["finalListEmpty"] is True
        )
        if primary_error or not cleanup_ok:
            result["status"] = "BLOCKED"
            result["error"] = primary_error or "C trace cleanup was not confirmed"
        elif result["traceLines"]:
            result["status"] = "COLLECTED"
        else:
            result["status"] = "NO_CALLS"
        (args.out_dir / "transcript.json").write_text(
            json.dumps(result, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )

    print(
        f"ctrace probe saved: {args.out_dir / 'transcript.json'} "
        f"status={result['status']} calls={result.get('callCount', 0)}"
    )
    return 0 if result["status"] in {"COLLECTED", "NO_CALLS"} else 1


if __name__ == "__main__":
    raise SystemExit(main())

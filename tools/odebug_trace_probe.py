#!/usr/bin/env python3
"""Run one isolated OpenDebug trace with TTL and strict cleanup checks."""

from __future__ import annotations

import argparse
import re
import sys
import time
from pathlib import Path
from typing import Any

from odebug_re_run import (
    command_reply_is_error,
    extract_json_payload,
    send_command,
    token_from_args,
)


SAFE_CLASS = re.compile(r"^[A-Za-z0-9_]+$")
SAFE_SELECTOR = re.compile(r"^[A-Za-z0-9_.$:@+\-]+$")


def validate_target(class_name: str, selector: str) -> None:
    if not SAFE_CLASS.fullmatch(class_name):
        raise ValueError("class name contains unsafe characters")
    if not SAFE_SELECTOR.fullmatch(selector):
        raise ValueError("selector contains unsafe characters")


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


def trace_lines(reply: str, class_name: str, selector: str) -> list[str]:
    pattern = re.compile(
        r"\[TANHook\].*\[(?:[+-])?"
        + re.escape(class_name)
        + r"\s+"
        + re.escape(selector)
        + r"\]"
    )
    return [line for line in reply.splitlines() if pattern.search(line)]


def evidence_available(reply: str) -> bool:
    return "无活跃 hook" in reply or not reply.strip()


def target_active(reply: str, class_name: str, selector: str) -> bool:
    return f"{class_name}|{selector}" in reply


def cleanup_target(
    host: str,
    port: int,
    token: str,
    transcript: list[dict[str, str]],
    result: dict[str, Any],
    *,
    timeout: float,
    idle_timeout: float,
    class_name: str,
    selector: str,
    installed: bool,
    initial_clean: bool,
) -> None:
    state = result["cleanup"]
    if installed:
        try:
            reply = require_reply(
                host, port, token,
                f"!re trace remove {class_name} {selector}",
                transcript, timeout=timeout, idle_timeout=idle_timeout,
            )
            state["remove"] = "已恢复" in reply
        except Exception as error:
            state["removeError"] = str(error)
    elif initial_clean:
        state["remove"] = None
    if initial_clean or installed:
        try:
            reply = require_reply(
                host, port, token, "!re trace clear", transcript,
                timeout=timeout, idle_timeout=idle_timeout,
            )
            state["clear"] = "已恢复" in reply
        except Exception as error:
            state["clearError"] = str(error)
        try:
            reply = require_reply(
                host, port, token, "!re trace list", transcript,
                timeout=timeout, idle_timeout=idle_timeout,
            )
            state["finalListEmpty"] = evidence_available(reply)
            state["finalList"] = reply
        except Exception as error:
            state["finalListError"] = str(error)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--port", type=int, default=4321, choices=(4321, 4322))
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--token-env", default="ODEBUG_TRACE_TOKEN")
    parser.add_argument("--class-name", required=True)
    parser.add_argument("--selector", required=True)
    parser.add_argument("--ttl", type=float, default=20.0)
    parser.add_argument("--observe-seconds", type=float, default=8.0)
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--idle-timeout", type=float, default=1.5)
    parser.add_argument("--out-dir", type=Path, required=True)
    return parser


def main() -> int:
    args = build_parser().parse_args()
    try:
        validate_target(args.class_name, args.selector)
        if not 2.0 <= args.ttl <= 60.0:
            raise ValueError("ttl must be between 2 and 60 seconds")
        if not 1.0 <= args.observe_seconds <= 40.0:
            raise ValueError("observe-seconds must be between 1 and 40")
        if args.ttl < args.observe_seconds + 2.0:
            raise ValueError("ttl must exceed observe-seconds by at least 2 seconds")
        if args.port != 4321:
            raise ValueError("trace probe requires the 4321 runtime console")
        token = token_from_args(args)
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    args.out_dir.mkdir(parents=True, exist_ok=True)
    transcript: list[dict[str, str]] = []
    result: dict[str, Any] = {
        "schema": "odebug-trace-probe-v1",
        "status": "RUNNING",
        "class": args.class_name,
        "selector": args.selector,
        "ttlSeconds": args.ttl,
        "observeSeconds": args.observe_seconds,
        "host": args.host,
        "port": args.port,
        "commands": [],
        "traceLines": [],
        "cleanup": {
            "remove": None,
            "clear": False,
            "finalListEmpty": False,
        },
    }
    initial_clean = False
    installed = False
    primary_error: str | None = None
    selector_command = f"!re selector {args.class_name} {args.selector}"
    add_command = (
        f"!re trace add {args.class_name} {args.selector} "
        f"--ttl {int(args.ttl)}"
    )
    log_command = "!re trace log 500"
    remove_command = f"!re trace remove {args.class_name} {args.selector}"
    clear_command = "!re trace clear"
    list_command = "!re trace list"

    try:
        initial_list = require_reply(
            args.host, args.port, token, list_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        if not evidence_available(initial_list):
            raise ValueError(
                "existing active hooks detected; refusing to overwrite trace state"
            )
        initial_clean = True

        selector_reply = require_reply(
            args.host, args.port, token, selector_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        if "found=yes" not in selector_reply:
            raise ValueError("selector was not found in the target process")
        result["selectorReply"] = selector_reply

        add_reply = require_reply(
            args.host, args.port, token, add_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        installed = True
        if "已 hook" not in add_reply:
            raise ValueError("trace add did not confirm installation")
        result["addReply"] = add_reply

        active_before = require_reply(
            args.host, args.port, token, list_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        result["activeBeforeObservation"] = active_before
        if not target_active(active_before, args.class_name, args.selector):
            raise ValueError("target hook is not active before observation")

        # The caller performs the one external gesture during this bounded window.
        time.sleep(args.observe_seconds)

        log_reply = require_reply(
            args.host, args.port, token, log_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        result["traceLog"] = log_reply
        result["traceLines"] = trace_lines(
            log_reply, args.class_name, args.selector
        )

        active_reply = require_reply(
            args.host, args.port, token, list_command, transcript,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
        )
        result["activeList"] = active_reply
        if not target_active(active_reply, args.class_name, args.selector):
            raise ValueError("target hook disappeared during observation")
        result["traceWindowComplete"] = True
        result["status"] = "RUNNING"
        result["callCount"] = len(result["traceLines"])
    except (OSError, ValueError) as error:
        primary_error = str(error)
    finally:
        cleanup_target(
            args.host, args.port, token, transcript, result,
            timeout=args.timeout, idle_timeout=args.idle_timeout,
            class_name=args.class_name, selector=args.selector,
            installed=installed, initial_clean=initial_clean,
        )
        result["commands"] = transcript
        cleanup_ok = (
            result["cleanup"]["remove"] is not False
            and result["cleanup"]["clear"] is True
            and result["cleanup"]["finalListEmpty"] is True
        )
        if primary_error or not cleanup_ok:
            result["status"] = "BLOCKED"
            result["error"] = primary_error or "trace cleanup was not confirmed"
        elif result["traceLines"]:
            result["status"] = "COLLECTED"
        else:
            result["status"] = "NO_CALLS"
        (args.out_dir / "transcript.json").write_text(
            __import__("json").dumps(result, ensure_ascii=False, indent=2, sort_keys=True)
            + "\n",
            encoding="utf-8",
        )

    print(
        f"trace probe saved: {args.out_dir / 'transcript.json'} "
        f"status={result['status']} calls={result.get('callCount', 0)}"
    )
    return 0 if result["status"] in {"COLLECTED", "NO_CALLS"} else 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Run an ODebug !re scenario and save transcript plus evidence JSON."""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import socket
import sys
import time
from pathlib import Path
from typing import Any


RESULT_PATH_RE = re.compile(r"文件:\s*(/[^\s]+\.json)")
RESPONSE_END_MARKER = b"__ODEBUG_END__"


def validate_evidence_identity(
    started_path: str | None,
    ended_path: str | None,
    stat_value: dict[str, Any] | None,
) -> int:
    if not started_path:
        raise ValueError("evidence begin did not report a JSON path")
    if not ended_path:
        raise ValueError("evidence end did not report a JSON path")
    if ended_path != started_path:
        raise ValueError(
            "evidence path changed during the scenario: "
            f"begin={started_path} end={ended_path}"
        )
    if not stat_value or stat_value.get("error"):
        raise ValueError("could not stat the evidence file created by this run")
    if stat_value.get("path") != started_path:
        raise ValueError("evidence stat returned a different file path")
    modified_at = stat_value.get("modifiedAt")
    if not isinstance(modified_at, str) or not modified_at:
        raise ValueError("evidence stat did not report modifiedAt")
    size = stat_value.get("size")
    if not isinstance(size, int) or size < 0:
        raise ValueError("evidence stat did not report a valid file size")
    return size


def load_json(path: Path) -> dict[str, Any]:
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise ValueError(f"scenario not found: {path}") from None
    except json.JSONDecodeError as error:
        raise ValueError(f"invalid scenario JSON: {error}") from error
    if not isinstance(value, dict):
        raise ValueError("scenario root must be a JSON object")
    return value


def validate_evidence_chunk(
    chunk_value: dict[str, Any] | None,
    evidence_path: str,
    expected_offset: int,
    expected_size: int,
) -> bytes:
    if not chunk_value:
        raise ValueError("evidence read returned no JSON payload")
    if chunk_value.get("error"):
        raise ValueError(
            "evidence read failed: "
            + str(chunk_value.get("error"))
        )
    if chunk_value.get("path") != evidence_path:
        raise ValueError("evidence read returned a different file path")
    if chunk_value.get("offset") != expected_offset:
        raise ValueError("evidence read returned a different offset")
    if chunk_value.get("size") != expected_size:
        raise ValueError("evidence read returned a different file size")
    if chunk_value.get("encoding") != "base64":
        raise ValueError("evidence read did not return base64 data")
    try:
        chunk = base64.b64decode(chunk_value.get("data", ""), validate=True)
    except Exception as error:
        raise ValueError(f"evidence read returned invalid base64: {error}") from error
    reported_length = chunk_value.get("length")
    if not isinstance(reported_length, int) or reported_length != len(chunk):
        raise ValueError("evidence read length does not match decoded data")
    if expected_offset + len(chunk) > expected_size:
        raise ValueError("evidence read returned bytes beyond the file size")
    if len(chunk) == 0 and expected_offset < expected_size:
        raise ValueError("evidence read ended before the complete file")
    return chunk


def validate_evidence_document(value: dict[str, Any] | None) -> dict[str, Any]:
    if value is None:
        raise ValueError("could not retrieve evidence JSON")
    if "truncated" in value and not isinstance(value["truncated"], bool):
        raise ValueError("evidence document truncated flag must be boolean")
    if value.get("truncated") is True:
        raise ValueError("evidence document reports truncated output")
    records = value.get("records")
    if not isinstance(records, list):
        raise ValueError("evidence document has no records array")
    for index, record in enumerate(records):
        if not isinstance(record, dict):
            raise ValueError(f"evidence record {index} must be an object")
        if "truncated" in record and not isinstance(record["truncated"], bool):
            raise ValueError(f"evidence record {index} truncated flag must be boolean")
        if record.get("truncated") is True:
            raise ValueError(f"evidence record {index} reports truncated output")
    return value


def token_from_args(args: argparse.Namespace) -> str:
    if args.token_file:
        return args.token_file.read_text(encoding="utf-8").strip()
    value = os.environ.get(args.token_env, "").strip()
    if value:
        return value
    raise ValueError(f"token missing: use --token-file or {args.token_env}")


def receive_reply(sock: socket.socket, idle_timeout: float) -> str:
    sock.settimeout(idle_timeout)
    value = bytearray()
    while True:
        try:
            chunk = sock.recv(65536)
        except socket.timeout:
            break
        if not chunk:
            break
        search_from = max(0, len(value) - len(RESPONSE_END_MARKER) + 1)
        value.extend(chunk)
        marker_at = value.find(RESPONSE_END_MARKER, search_from)
        if marker_at >= 0:
            return value[:marker_at].decode("utf-8", "replace")
    if not value:
        return ""
    raise ValueError("device response ended without __ODEBUG_END__; refusing partial reply")

def send_command(host: str, port: int, token: str, command: str,
                 timeout: float, idle_timeout: float,
                 retry_seconds: float = 0) -> str:
    deadline = time.time() + retry_seconds
    while True:
        try:
            sock = socket.create_connection((host, port), timeout=timeout)
            break
        except OSError:
            if time.time() >= deadline:
                raise
            time.sleep(1)
    with sock:
        sock.settimeout(1.0)
        try:
            banner = sock.recv(4096)
        except socket.timeout:
            banner = b""
        sock.sendall(f"AUTH {token} {command}\n".encode("utf-8"))
        reply = receive_reply(sock, idle_timeout)
        if not reply.strip():
            banner_text = banner.decode("utf-8", "replace").strip()
            suffix = f" after banner {banner_text!r}" if banner_text else ""
            raise ValueError(f"device returned no reply for command {command!r}{suffix}")
        return reply


def scenario_commands(scenario: dict[str, Any]) -> list[dict[str, Any]]:
    raw_steps = scenario.get("steps", scenario.get("commands", []))
    if not isinstance(raw_steps, list):
        raise ValueError("scenario steps must be an array")
    result: list[dict[str, Any]] = []
    for step in raw_steps:
        if isinstance(step, str):
            result.append({"command": step, "delay_ms": 0})
            continue
        if not isinstance(step, dict) or not isinstance(step.get("command"), str):
            raise ValueError(f"invalid scenario step: {step!r}")
        delay_ms = int(step.get("delay_ms", 0))
        timeout = step.get("timeout")
        if delay_ms < 0:
            raise ValueError("scenario delay_ms cannot be negative")
        item = {"command": step["command"], "delay_ms": delay_ms}
        if timeout is not None:
            timeout_value = float(timeout)
            if timeout_value <= 0:
                raise ValueError("scenario timeout must be positive")
            item["timeout"] = timeout_value
        result.append(item)
    return result


def build_plan(scenario: dict[str, Any]) -> list[dict[str, Any]]:
    name = str(scenario.get("name", "")).strip()
    if not name:
        raise ValueError("scenario.name is required")
    inputs = scenario.get("inputs", {})
    if not isinstance(inputs, dict):
        raise ValueError("scenario.inputs must be an object")

    plan = [{"command": f"!re evidence begin {name}", "delay_ms": 0}]
    for key in sorted(inputs):
        value = str(inputs[key]).replace("\n", " ")
        plan.append({"command": f"!re evidence input {key}={value}", "delay_ms": 0})
    plan.extend(scenario_commands(scenario))
    plan.append({"command": "!re evidence end", "delay_ms": 0})
    return plan


def extract_json_payload(reply: str) -> dict[str, Any] | None:
    start = reply.find("{")
    end = reply.rfind("}")
    if start < 0 or end < start:
        return None
    try:
        value = json.loads(reply[start:end + 1])
    except json.JSONDecodeError:
        return None
    return value if isinstance(value, dict) else None


def command_reply_is_error(command: str, reply: str) -> bool:
    """Reject explicit console/device failures even when text is non-empty."""
    if command.startswith("!cat "):
        # File contents can legitimately contain these words.
        return False
    # 主线程采样器的超时/取消是失败回执，不能因返回了JSON就标为完成。
    is_ui_capture = any(command == stem or command.startswith(stem + " ")
                        for stem in ("!re ui", "!re windowstate", "!re windowaction", "!vc", "!re vc"))
    if is_ui_capture:
        if "[truncated: VC dump budget]" in reply:
            return True
        payload = extract_json_payload(reply)
        if command == "!re windowaction" or command.startswith("!re windowaction "):
            return not (isinstance(payload, dict)
                        and payload.get("format") == "odebug-window-action-v1"
                        and payload.get("status") == "invoked"
                        and payload.get("actionMayHaveRun") is True
                        and payload.get("mainThread") is True)
        if isinstance(payload, dict) and payload.get("status") in {
            "timeout", "cancelled", "captureException", "emptyCapture", "invalidCapture",
            "imageMismatch", "ownerMismatch", "wrongThread", "invalidProfile", "unavailable", "partial",
        }:
            return True
    lines = [line.strip() for line in reply.splitlines() if line.strip()]
    for line in lines:
        if "❌" in line:
            return True
        if line == "格式错" or line.startswith("FAIL:"):
            return True
    return False


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scenario", type=Path)
    parser.add_argument("--host")
    parser.add_argument("--port", type=int, default=4321)
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--token-env", default="ODEBUG_RE_TOKEN")
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--idle-timeout", type=float, default=1.5)
    parser.add_argument("--retry-seconds", type=float, default=30.0)
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        scenario = load_json(args.scenario)
        plan = build_plan(scenario)
        host = args.host or scenario.get("host")
        if not args.dry_run and not host:
            raise ValueError("device host is required: use --host or scenario.host")
        token = "" if args.dry_run else token_from_args(args)
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    args.out_dir.mkdir(parents=True, exist_ok=True)
    transcript: list[dict[str, Any]] = []
    evidence_path: str | None = None
    started_evidence_path: str | None = None
    failure = None
    try:
        if args.dry_run:
            for step in plan:
                print(step["command"])
        else:
            for step in plan:
                command = step["command"]
                command_timeout = float(step.get("timeout", args.timeout))
                reply = send_command(
                    host,
                    args.port,
                    token,
                    command,
                    command_timeout,
                    args.idle_timeout,
                    args.retry_seconds,
                )
                transcript.append({"command": command, "reply": reply})
                match = RESULT_PATH_RE.search(reply)
                if command.startswith("!re evidence begin"):
                    if "证据会话已开始" not in reply or not match:
                        raise ValueError(
                            "evidence begin failed; refusing to run scenario commands: "
                            + reply.strip()
                        )
                    started_evidence_path = match.group(1)
                elif command_reply_is_error(command, reply):
                    raise ValueError(
                        f"device rejected scenario command {command!r}: "
                        + reply.strip()
                    )
                if command.startswith("!re evidence end") and match:
                    evidence_path = match.group(1)
                if step["delay_ms"] > 0:
                    time.sleep(step["delay_ms"] / 1000.0)

            if not started_evidence_path:
                raise ValueError("evidence begin did not report a JSON path")
            if not evidence_path:
                raise ValueError("evidence end did not report a JSON path")
            if evidence_path != started_evidence_path:
                raise ValueError(
                    "evidence path changed during the scenario: "
                    f"begin={started_evidence_path} end={evidence_path}"
                )

            evidence = None
            stat_command = f"!re evidence stat {evidence_path}"
            stat_reply = send_command(
                host, args.port, token, stat_command, args.timeout,
                args.idle_timeout, args.retry_seconds
            )
            transcript.append({"command": stat_command, "reply": stat_reply})
            stat_value = extract_json_payload(stat_reply)
            total_size = validate_evidence_identity(
                started_evidence_path, evidence_path, stat_value
            )
            if total_size > 0:
                chunks = bytearray()
                offset = 0
                while offset < total_size:
                    read_command = (
                        f"!re evidence read {evidence_path} 0x{offset:x} 262144"
                    )
                    read_reply = send_command(
                        host, args.port, token, read_command,
                        args.timeout, args.idle_timeout, args.retry_seconds,
                    )
                    transcript.append({"command": read_command, "reply": read_reply})
                    chunk_value = extract_json_payload(read_reply)
                    chunk = validate_evidence_chunk(
                        chunk_value, evidence_path, offset, total_size
                    )
                    chunks.extend(chunk)
                    offset += len(chunk)
                if len(chunks) == total_size:
                    try:
                        evidence = json.loads(chunks.decode("utf-8"))
                    except (UnicodeDecodeError, json.JSONDecodeError):
                        evidence = None

            if evidence is None:
                catReply = send_command(
                    host,
                    args.port,
                    token,
                    f"!cat {evidence_path}",
                    args.timeout,
                    args.idle_timeout,
                    args.retry_seconds,
                )
                transcript.append({"command": f"!cat {evidence_path}", "reply": catReply})
                evidence = extract_json_payload(catReply)
            evidence = validate_evidence_document(evidence)
            (args.out_dir / "evidence.json").write_text(
                json.dumps(evidence, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
                encoding="utf-8",
            )
    except (OSError, ValueError) as error:
        failure = str(error)
        print(f"error: {failure}", file=sys.stderr)
        print(f"transcript saved to {args.out_dir / 'transcript.json'}", file=sys.stderr)
        return 1
    finally:
        (args.out_dir / "transcript.json").write_text(
            json.dumps(
                {
                    "scenario": scenario.get("name"),
                    "host": host,
                    "port": args.port,
                    "dryRun": args.dry_run,
                    "steps": plan,
                    "transcript": transcript,
                    "evidencePath": evidence_path,
                    "startedEvidencePath": started_evidence_path,
                    "error": failure,
                },
                ensure_ascii=False,
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )
    print(f"saved {args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

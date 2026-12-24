#!/usr/bin/env python3
"""Install/watch a replica and optionally trigger the one-shot rescue plan."""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import socket
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path
from typing import Any

from odebug_re_run import receive_reply


SPRINGBOARD_RE = re.compile(
    r"^[ \t]*SpringBoard[ \t]+(?:进程ID|pid)[ \t]*[:：][ \t]*([1-9][0-9]*)[ \t]*\r?$",
    re.MULTILINE | re.IGNORECASE,
)
JBROOT_RE = re.compile(r"^[ \t]*jbroot:[ \t]*(/[^\s]*)[ \t]*\r?$", re.MULTILINE)
SAFE_STATE_RE = re.compile(
    r"^[ \t]*当前[ \t]*[:：][ \t]*(不存在|存在)(?=[ \t\r\n]|$)", re.MULTILINE
)


def load_token(path: Path | None, env_name: str) -> str:
    if path:
        token = path.read_text(encoding="utf-8").strip()
    else:
        token = os.environ.get(env_name, "").strip()
    if not token:
        raise ValueError(f"token missing: use --token-file or {env_name}")
    return token


def command(host: str, port: int, token: str, text: str,
            timeout: float = 5, idle_timeout: float = 1.5,
            retry_seconds: float = 60) -> str:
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
        sock.settimeout(1)
        try:
            sock.recv(4096)
        except socket.timeout:
            pass
        sock.sendall(f"AUTH {token} {text}\n".encode("utf-8"))
        reply = receive_reply(sock, idle_timeout)
        if not reply.strip():
            raise ValueError("device returned an empty framed reply")
        return reply


def port_open(host: str, port: int, timeout: float = 1.0) -> bool:
    try:
        with socket.create_connection((host, port), timeout=timeout):
            return True
    except OSError:
        return False


def mcp_healthy(host: str, port: int) -> bool | None:
    if port <= 0:
        return None
    try:
        with urllib.request.urlopen(
            f"http://{host}:{port}/health", timeout=2
        ) as response:
            return 200 <= response.status < 300
    except (OSError, urllib.error.URLError):
        return False


def extract_json(text: str) -> dict[str, Any] | None:
    start = text.find("{")
    end = text.rfind("}")
    if start < 0 or end < start:
        return None
    try:
        value = json.loads(text[start:end + 1])
    except json.JSONDecodeError:
        return None
    return value if isinstance(value, dict) else None


def resolve_jbroot(host: str, port: int, token: str) -> str:
    status = command(host, port, token, "!safe status", timeout=15, idle_timeout=1.5)
    match = JBROOT_RE.search(status)
    if not match:
        raise RuntimeError("cannot resolve odebugd jbroot from !safe status")
    return match.group(1).rstrip("/")


def upload_bytes(
    host: str,
    port: int,
    token: str,
    data: bytes,
    filename: str,
) -> str:
    # odebugd 自己与它 spawn 的 dpkg 可能看到不同的沙盒路径视图。上传到当前
    # jbroot 的真实 var/tmp，子进程与 !ls 都能访问；不要写 /tmp 或
    # /var/mobile/Media 的映射视图。
    device_path = filename
    if not filename.startswith("/"):
        jbroot = resolve_jbroot(host, port, token)
        device_path = f"{jbroot}/var/tmp/{filename}"
    basename = device_path.rsplit("/", 1)[-1]
    with socket.create_connection((host, port), timeout=5) as sock:
        sock.settimeout(15)
        try:
            sock.recv(4096)
        except socket.timeout:
            pass
        for offset in range(0, len(data), 16 * 1024):
            chunk = base64.b64encode(data[offset:offset + 16 * 1024]).decode("ascii")
            sock.sendall(
                f"AUTH {token} !putb {device_path} {chunk}\n".encode("utf-8")
            )
            reply = b""
            while b"__ODEBUG_END__" not in reply:
                part = sock.recv(65536)
                if not part:
                    raise RuntimeError("connection closed during package upload")
                reply += part
            text = reply.decode("utf-8", "replace")
            if "已追加" not in text:
                raise RuntimeError(text.strip())
        sock.sendall(f"AUTH {token} !pute {device_path}\n".encode("utf-8"))
        reply = b""
        while b"__ODEBUG_END__" not in reply:
            part = sock.recv(65536)
            if not part:
                raise RuntimeError("connection closed while finishing package upload")
            reply += part
        text = reply.decode("utf-8", "replace")
        if "失败" in text or "打不开" in text or "✅" not in text:
            raise RuntimeError(text.strip())
    listing = command(
        host, port, token,
        f"!ls {device_path.rsplit('/', 1)[0]}",
        timeout=20, idle_timeout=1.5,
    )
    if basename not in listing:
        raise RuntimeError("uploaded package is not visible to odebugd/dpkg view")
    return device_path


def upload_deb(host: str, port: int, token: str, deb: Path, *,
               jbroot: str | None = None) -> str:
    filename = f"odebug-guard-{uuid.uuid4().hex[:8]}.deb"
    if jbroot is not None:
        filename = f"{jbroot}/var/tmp/{filename}"
    return upload_bytes(host, port, token, deb.read_bytes(), filename)


def upload_verification_mode(
    host: str,
    port: int,
    token: str,
    mode: str,
    *,
    jbroot: str | None = None,
) -> str:
    """Write the package postinst one-shot marker inside the active jbroot."""
    if mode not in {"replica-enable", "original-enable"}:
        raise ValueError(f"unsupported verification mode: {mode}")
    if jbroot is None:
        jbroot = resolve_jbroot(host, port, token)
    # The package script derives this path from the same jbroot. Writing it
    # outside a single uploaded file avoids partial marker contents.
    marker = f"{jbroot}/var/mobile/TOJBReplica/.verification-mode"
    return upload_bytes(
        host,
        port,
        token,
        f"{mode}\n".encode("utf-8"),
        marker,
    )


def save_report(report: dict[str, Any], out: Path | None) -> str:
    encoded = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if out:
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(encoded, encoding="utf-8")
    return encoded


STATUS_FORMAT = "odebug-replica-guard-status-v1"
STATUS_FIELDS = ("jbroot", "springBoardPID", "safeMode")


def load_status_baseline(path: Path) -> dict[str, Any]:
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict) or data.get("format") != STATUS_FORMAT:
        raise ValueError("expected a status-only JSON snapshot")
    root = data.get("jbroot")
    pid = data.get("springBoardPID")
    if (not isinstance(root, str) or not re.fullmatch(r"/[^\s\x00]*", root)
            or type(pid) is not int or pid <= 0 or type(data.get("safeMode")) is not bool):
        raise ValueError("invalid status baseline: expected jbroot, positive PID and boolean safeMode")
    return data


def status_only(args: argparse.Namespace) -> int:
    if any((args.name, args.path, args.deb, args.verification_mode,
            args.respring_after_install, args.auto_rescue, args.dry_run)):
        print("error: --status-only cannot be combined with batch options", file=sys.stderr)
        return 2
    expected = args.expect_springboard_pid
    if expected is not None and expected <= 0:
        print("error: --expect-springboard-pid must be positive", file=sys.stderr)
        return 2
    try:
        baseline = None
        if args.expect_status is not None:
            if args.out is not None and (args.out.resolve() == args.expect_status.resolve()
                                         or (args.out.exists() and args.out.samefile(args.expect_status))):
                raise ValueError("--out must not overwrite the status baseline")
            baseline = load_status_baseline(args.expect_status)
        token = load_token(args.token_file, args.token_env)
        reply = command(args.host, args.daemon_port, token, "!safe status",
                        timeout=5, idle_timeout=3, retry_seconds=0)
        root = JBROOT_RE.search(reply)
        pid = SPRINGBOARD_RE.search(reply)
        safe_state = SAFE_STATE_RE.search(reply)
        if not (root and pid and safe_state):
            raise ValueError("status reply is missing jbroot, SpringBoard PID or marker state")
        report = {
            "format": STATUS_FORMAT,
            "jbroot": root.group(1),
            "springBoardPID": int(pid.group(1)),
            "safeMode": safe_state.group(1) == "存在",
        }
        if expected is not None:
            report["expectedSpringBoardPID"] = expected
            report["springBoardPIDMatches"] = report["springBoardPID"] == expected
        if baseline is not None:
            mismatches = [key for key in STATUS_FIELDS if report[key] != baseline[key]]
            report["expectedStatus"] = {key: baseline[key] for key in STATUS_FIELDS}
            report["statusMismatches"] = mismatches
            report["statusMatches"] = not mismatches
        print(save_report(report, args.out), end="")
        if report.get("springBoardPIDMatches") is False or report.get("statusMatches") is False:
            return 1
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    return 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True)
    parser.add_argument("--daemon-port", type=int, default=4322)
    parser.add_argument("--plugin-port", type=int, default=4321)
    parser.add_argument("--mcp-port", type=int, default=8099)
    parser.add_argument("--token-file", type=Path)
    parser.add_argument("--token-env", default="ODEBUG_TOKEN")
    parser.add_argument("--name")
    parser.add_argument("--status-only", action="store_true", help="read one device status snapshot")
    expected = parser.add_mutually_exclusive_group()
    expected.add_argument("--expect-springboard-pid", type=int,
                          help="fail a status-only check if the observed PID differs")
    expected.add_argument("--expect-status", type=Path,
                          help="compare with an earlier status-only JSON snapshot")
    parser.add_argument("--path", action="append", default=[],
                        help="replica file path to snapshot/quarantine; repeatable")
    parser.add_argument("--deb", type=Path)
    parser.add_argument(
        "--verification-mode",
        choices=("replica-enable", "original-enable"),
        help="write the package postinst one-shot switch marker before installation",
    )
    parser.add_argument(
        "--respring-after-install",
        action="store_true",
        help="issue !safe respring after dpkg; counted once by the rescue guard",
    )
    parser.add_argument("--watch-seconds", type=float, default=180)
    parser.add_argument("--sample-seconds", type=float, default=5)
    parser.add_argument("--pid-change-limit", type=int, default=2)
    parser.add_argument("--offline-grace", type=float, default=30)
    parser.add_argument("--auto-rescue", action="store_true")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--dry-run", action="store_true")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if args.status_only:
        return status_only(args)
    if args.expect_springboard_pid is not None or args.expect_status is not None:
        print("error: status expectations require --status-only", file=sys.stderr)
        return 2
    if not args.name:
        print("error: --name is required for a replica batch", file=sys.stderr)
        return 2
    if not args.path:
        print("error: provide at least one --path to snapshot", file=sys.stderr)
        return 2
    if args.verification_mode and not args.deb:
        print("error: --verification-mode requires --deb", file=sys.stderr)
        return 2
    token = "" if args.dry_run else load_token(args.token_file, args.token_env)
    report: dict[str, Any] = {
        "format": "odebug-replica-guard-v1",
        "name": args.name,
        "host": args.host,
        "paths": args.path,
        "dryRun": args.dry_run,
        "samples": [],
        "rescued": False,
    }

    begin_command = "!replica begin " + " ".join([args.name] + args.path)
    if args.dry_run:
        print(begin_command)
        if args.deb:
            print(f"upload {args.deb}")
            if args.verification_mode:
                print(f"write postinst marker {args.verification_mode}")
            print("!dpkg <uploaded-device-path>")
            if args.respring_after_install:
                print("!safe respring")
        print("!replica finish")
        print(f"watch {args.watch_seconds}s")
        if args.auto_rescue:
            print("!rescue plan quarantine")
            print("!rescue apply <plan-id>")
        report["status"] = "dry-run"
        save_report(report, args.out)
        return 0

    try:
        begin_reply = command(args.host, args.daemon_port, token, begin_command,
                              idle_timeout=2, retry_seconds=30)
        report["beginReply"] = begin_reply
        if "❌" in begin_reply:
            raise RuntimeError(begin_reply.strip())

        if args.deb:
            jbroot = resolve_jbroot(args.host, args.daemon_port, token)
            device_path = upload_deb(args.host, args.daemon_port, token, args.deb, jbroot=jbroot)
            report["devicePackagePath"] = device_path
            if args.verification_mode:
                report["verificationMarker"] = upload_verification_mode(
                    args.host,
                    args.daemon_port,
                    token,
                    args.verification_mode,
                    jbroot=jbroot,
                )
            install_reply = command(
                args.host, args.daemon_port, token, f"!dpkg {device_path}",
                idle_timeout=125, retry_seconds=60,
            )
            report["installReply"] = install_reply
            # odebugd uses the first line for the waitpid result and can take up to 120 seconds.
            if install_reply.partition("\n")[0].rstrip("\r") != "退出码=0":
                raise RuntimeError("installation did not report exit code 0; device state needs checking")
            if args.respring_after_install:
                report["respringReply"] = command(
                    args.host,
                    args.daemon_port,
                    token,
                    "!safe respring",
                    timeout=15,
                    idle_timeout=2,
                    retry_seconds=30,
                )
        finish_reply = command(
            args.host, args.daemon_port, token, "!replica finish",
            idle_timeout=2, retry_seconds=30,
        )
        report["finishReply"] = finish_reply
        if "❌" in finish_reply:
            raise RuntimeError(finish_reply.strip())
    except Exception as error:
        report.update(status="failed", failureReason=str(error))
        save_report(report, args.out)
        print(f"error: {error}", file=sys.stderr)
        return 1

    deadline = time.monotonic() + args.watch_seconds
    last_pid: int | None = None
    pid_changes = 0
    daemon_offline_since: float | None = None
    plugin_offline_since: float | None = None
    failure_reason: str | None = None
    while time.monotonic() < deadline:
        sample: dict[str, Any] = {"at": time.time()}
        try:
            status = command(args.host, args.daemon_port, token, "!safe status",
                             idle_timeout=1, retry_seconds=4)
            match = SPRINGBOARD_RE.search(status)
            marker = SAFE_STATE_RE.search(status)
            if match is None or marker is None:
                sample["daemonError"] = "status reply is missing SpringBoard PID or marker state"
                report["samples"].append(sample)
                failure_reason = "invalid-daemon-status"
                break
            pid = int(match.group(1))
            safe_mode = marker.group(1) == "存在"
            plugin_up = port_open(args.host, args.plugin_port)
            mcp_up = mcp_healthy(args.host, args.mcp_port)
            sample.update(
                {
                    "springBoardPID": pid,
                    "safeMode": safe_mode,
                    "pluginPort": plugin_up,
                    "mcp": mcp_up,
                }
            )
            if last_pid is not None and pid != last_pid:
                pid_changes += 1
            last_pid = pid
            daemon_offline_since = None
            if safe_mode or plugin_up:
                plugin_offline_since = None
            if pid_changes >= args.pid_change_limit:
                failure_reason = "springboard-pid-changes"
            elif not safe_mode and not plugin_up:
                observed_at = time.monotonic()
                if plugin_offline_since is None:
                    plugin_offline_since = observed_at
                elif observed_at - plugin_offline_since >= args.offline_grace:
                    failure_reason = "plugin-port-offline"
            if mcp_up is False and not safe_mode:
                sample["mcpOffline"] = True
        except Exception as error:
            sample["daemonError"] = str(error)
            # A daemon failure gives no valid plugin sample for this interval.
            plugin_offline_since = None
            observed_at = time.monotonic()
            if daemon_offline_since is None:
                daemon_offline_since = observed_at
            elif observed_at - daemon_offline_since >= args.offline_grace:
                failure_reason = "daemon-offline"
        report["samples"].append(sample)
        if failure_reason:
            break
        time.sleep(max(1, args.sample_seconds))

    report["pidChanges"] = pid_changes
    report["failureReason"] = failure_reason
    if failure_reason and failure_reason != "invalid-daemon-status" and args.auto_rescue:
        try:
            plan_reply = command(args.host, args.daemon_port, token,
                                 "!rescue plan quarantine", idle_timeout=2,
                                 retry_seconds=30)
            plan = extract_json(plan_reply)
            plan_id = plan.get("id") if plan else None
            if not isinstance(plan_id, str) or not re.fullmatch(r"[A-Za-z0-9-]+", plan_id):
                raise RuntimeError(f"could not parse rescue plan: {plan_reply}")
            report["rescuePlan"] = plan
            apply_reply = command(args.host, args.daemon_port, token,
                                  f"!rescue apply {plan_id}", idle_timeout=3,
                                  retry_seconds=90)
            report["rescueApplyReply"] = apply_reply
            applied = extract_json(apply_reply)
            if (not apply_reply.startswith(f"✅ rescue plan {plan_id} 已执行:")
                    or not applied or applied.get("id") != plan_id or applied.get("status") != "applied"):
                raise RuntimeError("rescue application was not confirmed by the daemon")
            report["rescued"] = True
        except Exception as error:
            report["rescueError"] = str(error)

    report["status"] = "failed" if failure_reason else "healthy"
    print(save_report(report, args.out), end="")
    return 1 if failure_reason else 0


if __name__ == "__main__":
    raise SystemExit(main())

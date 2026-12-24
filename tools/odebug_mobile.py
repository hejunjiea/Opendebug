#!/usr/bin/env python3
"""Host-side helper for driving an iPhone through ODebug 4321/4322.

It wraps the common two-port workflow:
  AUTH <token> <command>
  !open / !screen / !shot / HID on 4321
  !get / !run / !ps on 4322

No third-party modules are required. The token is read from --token or
ODEBUG_TOKEN (ODEBUG_WIRE_TOKEN is accepted for compatibility).
"""

import argparse
import base64
import hashlib
import math
import os
from pathlib import Path
import re
import socket
import sys
import time


END_MARKER = b"__ODEBUG_END__"
BANNER_MARKER = "输入 help 看命令菜单".encode("utf-8")
SCREENSHOT_PREFIX = "OK: screenshot 已保存 "
DEFAULT_SCREENSHOT_PATH = "/tmp/ODebugShot.jpg"


class ODebugError(RuntimeError):
    pass


def read_response(host, port, token, command, timeout=25.0, quiet=0.35):
    """Send one AUTH-prefixed command and return the decoded response text."""
    if "\n" in command or "\r" in command:
        raise ODebugError("command must be one line")
    if not token:
        raise ODebugError("debug token is required (--token or ODEBUG_TOKEN)")
    deadline = time.monotonic() + timeout
    data = bytearray()
    sock = socket.create_connection((host, port), timeout=min(timeout, 3.0))
    sock.settimeout(0.2)
    try:
        sock.sendall(("AUTH %s %s\n" % (token, command)).encode("utf-8"))
        banner_end = -1
        response_started = False
        last_byte_at = 0.0
        while time.monotonic() < deadline:
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                now = time.monotonic()
                if response_started and now - last_byte_at >= quiet:
                    break
                continue
            if not chunk:
                break
            data.extend(chunk)
            if data.find(END_MARKER) >= 0:
                break
            if banner_end < 0:
                banner_at = data.find(BANNER_MARKER)
                if banner_at >= 0:
                    newline_at = data.find(b"\n", banner_at)
                    if newline_at >= 0:
                        banner_end = newline_at + 1
            if banner_end >= 0 and len(data) > banner_end:
                response_started = True
                last_byte_at = time.monotonic()
        else:
            raise ODebugError("timed out waiting for %s:%s response" % (host, port))
    finally:
        sock.close()

    marker_at = data.find(END_MARKER)
    if marker_at >= 0:
        del data[marker_at:]
    banner_at = data.find(BANNER_MARKER)
    if banner_at >= 0:
        newline_at = data.find(b"\n", banner_at)
        if newline_at >= 0:
            del data[:newline_at + 1]
    return data.decode("utf-8", "replace")


def require_line_value(value, label):
    if not value:
        raise ODebugError("%s is required" % label)
    if any(ch in value for ch in (" ", "\t", "\r", "\n")):
        raise ODebugError("%s must not contain whitespace" % label)
    return value


def decode_get_response(text):
    header = re.search(r"bytes=(\d+)", text)
    match = re.search(
        r"-----BEGIN BASE64-----\s*(.*?)\s*-----END BASE64-----", text, re.S
    )
    if not match:
        first = text.strip().splitlines()[0] if text.strip() else "(empty response)"
        raise ODebugError("!get returned no BASE64 block: %s" % first)
    compact = re.sub(r"\s+", "", match.group(1))
    try:
        payload = base64.b64decode(compact, validate=True)
    except Exception as error:
        raise ODebugError("!get returned invalid base64: %s" % error)
    if header and int(header.group(1)) != len(payload):
        raise ODebugError(
            "!get byte count mismatch: header=%s decoded=%d"
            % (header.group(1), len(payload))
        )
    return payload


class MobileClient:
    def __init__(self, args):
        self.host = args.host
        self.console_port = args.console_port
        self.daemon_port = args.daemon_port
        self.token = args.token
        self.timeout = args.timeout

    def console(self, command, timeout=None):
        return read_response(
            self.host,
            self.console_port,
            self.token,
            command,
            timeout=self.timeout if timeout is None else timeout,
        )

    def daemon(self, command, timeout=None):
        return read_response(
            self.host,
            self.daemon_port,
            self.token,
            command,
            timeout=self.timeout if timeout is None else timeout,
        )

    def fetch(self, device_path, max_bytes=1048576):
        response = self.daemon("!get %s %d" % (device_path, max_bytes))
        return response, decode_get_response(response)

    def screenshot(self, device_path):
        require_line_value(device_path, "device screenshot path")
        if not device_path.startswith("/"):
            raise ODebugError("screenshot path must be absolute")
        response = self.console("!shot %s" % device_path)
        first = response.strip().splitlines()[0] if response.strip() else ""
        if not first.startswith(SCREENSHOT_PREFIX):
            raise ODebugError("screenshot failed: %s" % (first or "(empty response)"))
        saved_path = first[len(SCREENSHOT_PREFIX):].strip()
        _, payload = self.fetch(saved_path, 4 * 1024 * 1024)
        return {
            "device_path": saved_path,
            "bytes": len(payload),
            "data": payload,
            "sha256": hashlib.sha256(payload).hexdigest(),
        }


def format_number(value):
    if float(value).is_integer():
        return str(int(value))
    return repr(float(value))


def add_verify_flags(parser):
    parser.add_argument(
        "--verify",
        action="store_true",
        help="take before/after screenshots and compare SHA-256",
    )
    parser.add_argument(
        "--settle",
        type=float,
        default=0.8,
        help="seconds to wait before the after screenshot (default 0.8)",
    )


def validate_coordinate(value, label):
    if not math.isfinite(value):
        raise ODebugError("%s must be finite" % label)
    return value


def validate_range(value, low, high, label):
    if not math.isfinite(value) or value < low or value > high:
        raise ODebugError("%s must be %s..%s" % (label, low, high))
    return value


def run_gesture(client, args, command):
    before = None
    if args.verify:
        before = client.screenshot(DEFAULT_SCREENSHOT_PATH)
        print("before: sha256=%s bytes=%d" % (before["sha256"], before["bytes"]))
    response = client.console(command)
    print(response)
    if args.verify:
        if not response.strip().startswith("OK: HID 事件已提交"):
            print("verify: skipped (HID command was not accepted)")
            return 1
        time.sleep(max(0.0, args.settle))
        after = client.screenshot(DEFAULT_SCREENSHOT_PATH)
        changed = before["sha256"] != after["sha256"]
        print(
            "after: sha256=%s bytes=%d\nverify: screen changed=%s before_sha256=%s after_sha256=%s"
            % (
                after["sha256"],
                after["bytes"],
                "YES" if changed else "NO",
                before["sha256"],
                after["sha256"],
            )
        )
    return 0 if response.strip().startswith("OK:") else 1


def command_raw_console(client, args):
    command = " ".join(args.command).strip()
    if not command:
        raise ODebugError("raw-console requires a command")
    print(client.console(command), end="" if command.endswith("\n") else "\n")
    return 0


def command_raw_daemon(client, args):
    command = " ".join(args.command).strip()
    if not command:
        raise ODebugError("raw-daemon requires a command")
    print(client.daemon(command), end="" if command.endswith("\n") else "\n")
    return 0


def command_open(client, args):
    target = require_line_value(args.target, "target")
    validate_range(args.wait_ms, 0, 10000, "wait_ms")
    response = client.console("!open %s %d" % (target, args.wait_ms), timeout=max(client.timeout, 15.0))
    print(response)
    return 0 if response.strip().startswith(("OK:", "ACCEPTED:")) else 1


def command_screen(client, args):
    print(client.console("!screen"))
    return 0


def command_hid_status(client, args):
    print(client.console("!hid status"))
    return 0


def command_shot(client, args):
    require_line_value(args.device_path, "device screenshot path")
    shot = client.screenshot(args.device_path)
    output = Path(args.out)
    if output.parent and not output.parent.exists():
        output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(shot["data"])
    print(
        "OK: screenshot saved %s bytes=%d sha256=%s jpeg=%s"
        % (
            output,
            shot["bytes"],
            shot["sha256"],
            "YES" if shot["data"][:2] == b"\xff\xd8" else "NO",
        )
    )
    return 0


def command_get(client, args):
    path = require_line_value(args.path, "device path")
    validate_range(args.max_bytes, 1, 4194304, "max_bytes")
    response, payload = client.fetch(path, args.max_bytes)
    output = Path(args.out) if args.out else Path(os.path.basename(path) or "odebug_get.bin")
    if output.parent and not output.parent.exists():
        output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(payload)
    print(
        "OK: saved %s bytes=%d sha256=%s"
        % (output, len(payload), hashlib.sha256(payload).hexdigest())
    )
    return 0


def command_tap(client, args):
    for name in ("x", "y"):
        validate_coordinate(getattr(args, name), name)
    return run_gesture(
        client, args, "!tap %s %s" % (format_number(args.x), format_number(args.y))
    )


def command_swipe(client, args):
    for name in ("x1", "y1", "x2", "y2"):
        validate_coordinate(getattr(args, name), name)
    validate_range(args.ms, 1, 30000, "ms")
    validate_range(args.steps, 1, 500, "steps")
    command = "!swipe %s %s %s %s %s %d" % (
        format_number(args.x1),
        format_number(args.y1),
        format_number(args.x2),
        format_number(args.y2),
        format_number(args.ms),
        args.steps,
    )
    return run_gesture(client, args, command)


def command_long(client, args):
    validate_coordinate(args.x, "x")
    validate_coordinate(args.y, "y")
    validate_range(args.ms, 1, 30000, "ms")
    return run_gesture(
        client, args, "!long %s %s %s" % (
            format_number(args.x), format_number(args.y), format_number(args.ms)
        )
    )


def command_drag(client, args):
    for name in ("x1", "y1", "x2", "y2"):
        validate_coordinate(getattr(args, name), name)
    validate_range(args.hold_ms, 0, 30000, "hold_ms")
    validate_range(args.move_ms, 0, 30000, "move_ms")
    validate_range(args.steps, 2, 500, "steps")
    command = "!drag %s %s %s %s %s %s %d" % (
        format_number(args.x1),
        format_number(args.y1),
        format_number(args.x2),
        format_number(args.y2),
        format_number(args.hold_ms),
        format_number(args.move_ms),
        args.steps,
    )
    return run_gesture(client, args, command)


def command_smoke(client, args):
    screen = client.console("!screen")
    hid = client.console("!hid status")
    processes = client.daemon("!ps odebugd")
    print("== 4321 !screen ==\n%s" % screen.strip())
    print("== 4321 !hid status ==\n%s" % hid.strip())
    print("== 4322 !ps odebugd ==\n%s" % processes.strip())
    checks = {
        "screen contract": "interactionAllowed=" in screen,
        "dynamic sender status": "touchscreenService=" in hid and "senderID=" in hid,
        "daemon process": "odebugd" in processes,
    }
    for name, ok in checks.items():
        print("smoke: %-22s %s" % (name, "PASS" if ok else "FAIL"))
    return 0 if all(checks.values()) else 1


def build_parser():
    parser = argparse.ArgumentParser(
        description="Drive the iPhone through ODebug 4321/4322 (AUTH, screenshots, HID, !get)."
    )
    parser.add_argument(
        "--host",
        default=os.environ.get("ODEBUG_HOST", "127.0.0.1"),
        help="ODebug host (default: ODEBUG_HOST or 127.0.0.1)",
    )
    parser.add_argument("--console-port", type=int, default=4321)
    parser.add_argument("--daemon-port", type=int, default=4322)
    parser.add_argument(
        "--token",
        default=os.environ.get("ODEBUG_TOKEN") or os.environ.get("ODEBUG_WIRE_TOKEN", ""),
        help="debug token (default: ODEBUG_TOKEN / ODEBUG_WIRE_TOKEN)",
    )
    parser.add_argument("--timeout", type=float, default=25.0)
    sub = parser.add_subparsers(dest="subcommand", required=True)

    p = sub.add_parser("raw-console", help="send one raw command to SpringBoard 4321")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(func=command_raw_console)

    p = sub.add_parser("raw-daemon", help="send one raw command to odebugd 4322")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(func=command_raw_daemon)

    p = sub.add_parser("open", help="open an app bundleId or URL and verify the foreground app")
    p.add_argument("target")
    p.add_argument("wait_ms", nargs="?", type=int, default=3000)
    p.set_defaults(func=command_open)

    p = sub.add_parser("screen", help="read fixed/interface coordinates and interaction gate")
    p.set_defaults(func=command_screen)

    p = sub.add_parser("hid-status", help="read SenderID source and last submitted HID event")
    p.set_defaults(func=command_hid_status)

    p = sub.add_parser("shot", help="take a screenshot, fetch it via 4322, and save locally")
    p.add_argument("--device-path", default=DEFAULT_SCREENSHOT_PATH)
    p.add_argument("--out", default="ODebugShot.jpg")
    p.set_defaults(func=command_shot)

    p = sub.add_parser("get", help="read a device regular file via 4322 !get and decode it")
    p.add_argument("path")
    p.add_argument("--out")
    p.add_argument("--max-bytes", type=int, default=1048576)
    p.set_defaults(func=command_get)

    p = sub.add_parser("tap", help="single-finger tap in fixed screen coordinates")
    p.add_argument("x", type=float)
    p.add_argument("y", type=float)
    add_verify_flags(p)
    p.set_defaults(func=command_tap)

    p = sub.add_parser("swipe", help="single-finger swipe in fixed screen coordinates")
    p.add_argument("x1", type=float)
    p.add_argument("y1", type=float)
    p.add_argument("x2", type=float)
    p.add_argument("y2", type=float)
    p.add_argument("ms", nargs="?", type=float, default=300)
    p.add_argument("steps", nargs="?", type=int, default=20)
    add_verify_flags(p)
    p.set_defaults(func=command_swipe)

    p = sub.add_parser("long", help="single-finger long press")
    p.add_argument("x", type=float)
    p.add_argument("y", type=float)
    p.add_argument("ms", nargs="?", type=float, default=500)
    add_verify_flags(p)
    p.set_defaults(func=command_long)

    p = sub.add_parser("drag", help="single-finger hold, move, release")
    p.add_argument("x1", type=float)
    p.add_argument("y1", type=float)
    p.add_argument("x2", type=float)
    p.add_argument("y2", type=float)
    p.add_argument("hold_ms", nargs="?", type=float, default=500)
    p.add_argument("move_ms", nargs="?", type=float, default=300)
    p.add_argument("steps", nargs="?", type=int, default=20)
    add_verify_flags(p)
    p.set_defaults(func=command_drag)

    p = sub.add_parser("smoke", help="read-only 4321/4322 smoke check")
    p.set_defaults(func=command_smoke)
    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if not args.token:
            raise ODebugError("debug token is required: pass --token or set ODEBUG_TOKEN")
        client = MobileClient(args)
        return args.func(client, args)
    except (ODebugError, OSError, ValueError) as error:
        print("odebug_mobile: %s" % error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""OpenDebug 电脑端工具：通过 4321/4322 两端口连接、操作手机并导出证据。

流程：先 AUTH <令牌> <命令>，再在 4321 插件控制台执行 !open / !screen /
!shot / !tap 等，在 4322 守护进程执行 !get / !ps 等。

常用步骤：
  doctor                         只读连接检查（端口、令牌、插件、HID、守护进程）
  shot / tap --verify / swipe    截图、点击滑动并对比前后画面
  text "文本" / key enter        向当前焦点输入文本、发送特殊按键（不自动回车）
  --evidence-dir 目录            把截图、日志、身份与结果写入分组证据目录

只使用 Python 3 标准库。令牌从 --token 或环境变量 ODEBUG_TOKEN 读取
（兼容 ODEBUG_WIRE_TOKEN），不会写入证据包、日志或命令记录。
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

from odebug_evidence import EvidenceRecorder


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
    def __init__(self, args, recorder=None):
        self.host = args.host
        self.console_port = args.console_port
        self.daemon_port = args.daemon_port
        self.token = args.token
        self.timeout = args.timeout
        self.recorder = recorder

    def _call(self, channel, port, command, timeout):
        started = time.monotonic()
        response = ""
        error = None
        try:
            response = read_response(self.host, port, self.token, command, timeout=timeout)
            return response
        except Exception as exc:
            error = exc
            raise
        finally:
            if self.recorder is not None:
                stripped = response.strip()
                ok = error is None and not stripped.startswith(("FAIL", "❌"))
                self.recorder.record_exchange(
                    channel,
                    command,
                    response,
                    ok=ok,
                    duration_ms=(time.monotonic() - started) * 1000.0,
                    error=str(error) if error is not None else None,
                )

    def console(self, command, timeout=None):
        return self._call(
            "console",
            self.console_port,
            command,
            self.timeout if timeout is None else timeout,
        )

    def daemon(self, command, timeout=None):
        return self._call(
            "daemon",
            self.daemon_port,
            command,
            self.timeout if timeout is None else timeout,
        )

    def fetch(self, device_path, max_bytes=1048576):
        response = self.daemon("!get %s %d" % (device_path, max_bytes))
        return response, decode_get_response(response)

    def screenshot(self, device_path, label=None):
        require_line_value(device_path, "device screenshot path")
        if not device_path.startswith("/"):
            raise ODebugError("screenshot path must be absolute")
        response = self.console("!shot %s" % device_path)
        first = response.strip().splitlines()[0] if response.strip() else ""
        if not first.startswith(SCREENSHOT_PREFIX):
            raise ODebugError("screenshot failed: %s" % (first or "(empty response)"))
        saved_path = first[len(SCREENSHOT_PREFIX):].strip()
        _, payload = self.fetch(saved_path, 4 * 1024 * 1024)
        result = {
            "device_path": saved_path,
            "bytes": len(payload),
            "data": payload,
            "sha256": hashlib.sha256(payload).hexdigest(),
        }
        if self.recorder is not None:
            result["evidence"] = self.recorder.save_screenshot(label or "screenshot", payload)
        return result


def format_number(value):
    if float(value).is_integer():
        return str(int(value))
    return repr(float(value))


def add_verify_flags(parser):
    parser.add_argument(
        "--verify",
        action="store_true",
        help="操作前后各截一张图并比较 SHA-256（字节变化不等于界面语义变化）",
    )
    parser.add_argument(
        "--settle",
        type=float,
        default=0.8,
        help="操作后等待多少秒再截第二张图（默认 0.8）",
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
        before = client.screenshot(DEFAULT_SCREENSHOT_PATH, label="before")
        print("before: sha256=%s bytes=%d" % (before["sha256"], before["bytes"]))
    response = client.console(command)
    print(response)
    if args.verify:
        if not response.strip().startswith("OK: HID 事件已提交"):
            print("verify: skipped (HID command was not accepted)")
            if getattr(client, "recorder", None) is not None:
                client.recorder.add_check("hid_accepted", False, "HID 命令未被接受，未做前后截图对比")
            return 1
        time.sleep(max(0.0, args.settle))
        after = client.screenshot(DEFAULT_SCREENSHOT_PATH, label="after")
        changed = before["sha256"] != after["sha256"]
        if getattr(client, "recorder", None) is not None:
            client.recorder.add_check(
                "screen_changed",
                changed,
                "before_sha256=%s after_sha256=%s" % (before["sha256"], after["sha256"]),
            )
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


def command_text(client, args):
    text = args.text
    if not text:
        raise ODebugError("text requires non-empty text")
    if any(ch in text for ch in ("\r", "\n", "\x00")):
        raise ODebugError("text must be a single line without CR, LF or NUL")
    response = client.console("!text " + text)
    print(response)
    return 0 if response.strip().startswith("✅") else 1


def command_key(client, args):
    key = require_line_value(args.key, "key")
    response = client.console("!key " + key)
    print(response)
    return 0 if response.strip().startswith("✅") else 1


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
    recorder = getattr(client, "recorder", None)
    if recorder is not None:
        for name, ok in checks.items():
            recorder.add_check(name, ok)
        recorder.set_identity("screen_contract", _first_matching_line(screen, "interactionAllowed="))
        recorder.set_identity("hid_status", _first_matching_line(hid, "touchscreenService="))
        recorder.set_identity("daemon_process_running", checks["daemon process"])
    return 0 if all(checks.values()) else 1


def command_doctor(client, args):
    checks = []

    def probe(label, call, tokens):
        try:
            text = call()
        except (ODebugError, OSError) as error:
            checks.append((label, False, "连接失败：%s" % error, ""))
            return
        missing = [token for token in tokens if token not in text]
        detail = "正常" if not missing else "响应缺少 " + "、".join(missing)
        checks.append((label, not missing, detail, text))

    probe("4321 插件控制台 !screen", lambda: client.console("!screen"), ["interactionAllowed="])
    probe(
        "4321 动态发送者 !hid status",
        lambda: client.console("!hid status"),
        ["touchscreenService=", "senderID="],
    )
    probe("4322 守护进程 !ps odebugd", lambda: client.daemon("!ps odebugd"), ["odebugd"])

    print("OpenDebug 连接检查（只读）")
    print(
        "目标：%s  控制台端口：%d  守护端口：%d"
        % (client.host, client.console_port, client.daemon_port)
    )
    for label, ok, detail, _ in checks:
        print("[%s] %s：%s" % ("通过" if ok else "失败", label, detail))
    all_ok = all(ok for _, ok, _, _ in checks)
    print(
        "结论：%s"
        % (
            "连接正常，可以开始操作手机"
            if all_ok
            else "存在失败项：请检查端口转发、调试令牌，或确认插件与 odebugd 已启动"
        )
    )
    recorder = getattr(client, "recorder", None)
    if recorder is not None:
        for label, ok, detail, _ in checks:
            recorder.add_check(label, ok, detail)
        recorder.set_identity("screen_contract", _first_matching_line(checks[0][3], "interactionAllowed="))
        recorder.set_identity("hid_status", _first_matching_line(checks[1][3], "touchscreenService="))
        recorder.set_identity("daemon_process_running", "odebugd" in checks[2][3])
    return 0 if all_ok else 1


def _first_matching_line(text, token):
    lines = [line.strip() for line in (text or "").strip().splitlines() if line.strip()]
    for line in lines:
        if token in line:
            return line
    return lines[0] if lines else ""


class _ChineseArgumentParser(argparse.ArgumentParser):
    def format_usage(self):
        text = super().format_usage()
        if text.startswith("usage: "):
            return "用法：" + text[len("usage: "):]
        return text

    def format_help(self):
        text = super().format_help()
        if text.startswith("usage: "):
            return "用法：" + text[len("usage: "):]
        return text


def _localize_parser(parser):
    parser._positionals.title = "位置参数"
    parser._optionals.title = "选项"
    for action in parser._actions:
        if isinstance(action, argparse._HelpAction):
            action.help = "显示本帮助并退出"
    return parser


def build_parser():
    parser = _localize_parser(_ChineseArgumentParser(
        prog="odebug_mobile.py",
        description="OpenDebug 电脑端工具：连接越狱手机，截图、点击滑动、读取文件，并导出分组证据。",
        epilog=(
            "常用示例（全局选项放在子命令之前）：\n"
            "  连接检查：python3 tools/odebug_mobile.py --token <令牌> doctor\n"
            "  截图：    python3 tools/odebug_mobile.py --token <令牌> shot --out before.jpg\n"
            "  点击：    python3 tools/odebug_mobile.py --token <令牌> tap 180 277 --verify\n"
            "  证据包：  python3 tools/odebug_mobile.py --token <令牌> --evidence-dir evidence/run1 --evidence-zip evidence/run1.zip doctor\n"
            "令牌只从 --token 或环境变量 ODEBUG_TOKEN 读取，不会写入证据包、日志或命令记录。"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    ))
    parser.add_argument(
        "--host",
        default=os.environ.get("ODEBUG_HOST", "127.0.0.1"),
        help="手机地址（默认读取 ODEBUG_HOST，未设置时为 127.0.0.1）",
    )
    parser.add_argument("--console-port", type=int, default=4321, help="插件控制台端口（默认 4321）")
    parser.add_argument("--daemon-port", type=int, default=4322, help="守护进程端口（默认 4322）")
    parser.add_argument(
        "--token",
        default=os.environ.get("ODEBUG_TOKEN") or os.environ.get("ODEBUG_WIRE_TOKEN", ""),
        help="调试令牌（默认读取 ODEBUG_TOKEN，兼容 ODEBUG_WIRE_TOKEN；不要写进命令历史）",
    )
    parser.add_argument("--timeout", type=float, default=25.0, help="单条命令等待秒数（默认 25）")
    parser.add_argument(
        "--evidence-dir",
        help="把截图、日志、身份与结果写入该证据目录（分组保存，自动脱敏）",
    )
    parser.add_argument(
        "--evidence-zip",
        help="本轮结束后把证据目录打包成 zip 文件（需同时指定 --evidence-dir）",
    )
    sub = parser.add_subparsers(dest="subcommand", required=True)

    p = sub.add_parser("raw-console", help="向 4321 插件控制台原样发送一条命令")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(func=command_raw_console)

    p = sub.add_parser("raw-daemon", help="向 4322 守护进程原样发送一条命令")
    p.add_argument("command", nargs=argparse.REMAINDER)
    p.set_defaults(func=command_raw_daemon)

    p = sub.add_parser("open", help="打开 App 的 bundleId 或 URL，并确认前台结果")
    p.add_argument("target", help="bundleId 或 URL")
    p.add_argument("wait_ms", nargs="?", type=int, default=3000, help="等待毫秒数（默认 3000）")
    p.set_defaults(func=command_open)

    p = sub.add_parser("screen", help="读取固定坐标、界面坐标与交互开关状态")
    p.set_defaults(func=command_screen)

    p = sub.add_parser("hid-status", help="读取 SenderID 来源与最近一次 HID 事件")
    p.set_defaults(func=command_hid_status)

    p = sub.add_parser("shot", help="截屏，经 4322 取回并保存到电脑")
    p.add_argument("--device-path", default=DEFAULT_SCREENSHOT_PATH, help="手机上暂存截图的路径")
    p.add_argument("--out", default="ODebugShot.jpg", help="保存到电脑的路径（默认 ODebugShot.jpg）")
    p.set_defaults(func=command_shot)

    p = sub.add_parser("get", help="经 4322 !get 读取手机上的普通文件并解码保存")
    p.add_argument("path", help="手机上的文件路径")
    p.add_argument("--out", help="保存到电脑的路径（默认取文件名）")
    p.add_argument("--max-bytes", type=int, default=1048576, help="最大字节数（1..4194304）")
    p.set_defaults(func=command_get)

    p = sub.add_parser("tap", help="在固定屏幕坐标单击")
    p.add_argument("x", type=float, help="横坐标（点）")
    p.add_argument("y", type=float, help="纵坐标（点）")
    add_verify_flags(p)
    p.set_defaults(func=command_tap)

    p = sub.add_parser("swipe", help="在固定屏幕坐标单指滑动")
    p.add_argument("x1", type=float, help="起点横坐标")
    p.add_argument("y1", type=float, help="起点纵坐标")
    p.add_argument("x2", type=float, help="终点横坐标")
    p.add_argument("y2", type=float, help="终点纵坐标")
    p.add_argument("ms", nargs="?", type=float, default=300, help="滑动耗时毫秒（默认 300）")
    p.add_argument("steps", nargs="?", type=int, default=20, help="分步数（默认 20）")
    add_verify_flags(p)
    p.set_defaults(func=command_swipe)

    p = sub.add_parser("long", help="单指长按")
    p.add_argument("x", type=float, help="横坐标（点）")
    p.add_argument("y", type=float, help="纵坐标（点）")
    p.add_argument("ms", nargs="?", type=float, default=500, help="按住毫秒数（默认 500）")
    add_verify_flags(p)
    p.set_defaults(func=command_long)

    p = sub.add_parser("drag", help="单指按住、移动、松开")
    p.add_argument("x1", type=float, help="起点横坐标")
    p.add_argument("y1", type=float, help="起点纵坐标")
    p.add_argument("x2", type=float, help="终点横坐标")
    p.add_argument("y2", type=float, help="终点纵坐标")
    p.add_argument("hold_ms", nargs="?", type=float, default=500, help="按住毫秒数（默认 500）")
    p.add_argument("move_ms", nargs="?", type=float, default=300, help="移动耗时毫秒（默认 300）")
    p.add_argument("steps", nargs="?", type=int, default=20, help="分步数（默认 20）")
    add_verify_flags(p)
    p.set_defaults(func=command_drag)

    p = sub.add_parser("text", help="向当前焦点输入文本（不自动回车，可含空格与中文）")
    p.add_argument("text", help="要输入的文本；不能含换行或 NUL")
    p.set_defaults(func=command_text)

    p = sub.add_parser("key", help="发送特殊按键（如 home、enter、delete、volumeUp）")
    p.add_argument("key", help="按键名，不能含空白")
    p.set_defaults(func=command_key)

    p = sub.add_parser("doctor", help="只读连接检查：端口、令牌、插件、HID 与守护进程")
    p.set_defaults(func=command_doctor)

    p = sub.add_parser("smoke", help="只读快速自检（英文输出，兼容旧脚本）")
    p.set_defaults(func=command_smoke)
    for action in parser._actions:
        if isinstance(action, argparse._SubParsersAction):
            help_by_name = {choice.dest: choice.help for choice in action._choices_actions}
            for child_name, child in action.choices.items():
                _localize_parser(child)
                if child.description is None:
                    child.description = help_by_name.get(child_name)
    return parser


def _finalize_evidence(recorder, args, exit_code, error_text):
    try:
        recorder.finalize(exit_code=exit_code, error=error_text)
    except OSError as error:
        print("odebug_mobile: 证据写入失败: %s" % error, file=sys.stderr)
        return exit_code if exit_code != 0 else 1
    print("证据已保存: %s" % recorder.directory)
    if args.evidence_zip:
        try:
            archive = recorder.export_zip(args.evidence_zip)
        except OSError as error:
            print("odebug_mobile: 证据压缩包写入失败: %s" % error, file=sys.stderr)
            return exit_code if exit_code != 0 else 1
        print("证据压缩包: %s" % archive)
    return exit_code


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    recorder = None
    exit_code = 1
    error_text = None
    try:
        if args.evidence_zip and not args.evidence_dir:
            raise ODebugError("--evidence-zip requires --evidence-dir")
        if args.evidence_dir:
            recorder = EvidenceRecorder(
                args.evidence_dir,
                host=args.host,
                console_port=args.console_port,
                daemon_port=args.daemon_port,
                token=args.token,
            )
        if not args.token:
            raise ODebugError("debug token is required: pass --token or set ODEBUG_TOKEN")
        client = MobileClient(args, recorder=recorder)
        exit_code = int(args.func(client, args) or 0)
    except (ODebugError, OSError, ValueError) as error:
        error_text = str(error)
        exit_code = 1
        print("odebug_mobile: %s" % error, file=sys.stderr)
    finally:
        if recorder is not None:
            exit_code = _finalize_evidence(recorder, args, exit_code, error_text)
    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())

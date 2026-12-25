#!/usr/bin/env python3
"""Offline tests for the host-side evidence recorder and doctor command."""

import base64
import contextlib
import hashlib
import io
import json
import socket
import sys
import tempfile
import threading
import unittest
import zipfile
from pathlib import Path

TOOLS = Path(__file__).resolve().parent.parent / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import odebug_evidence  # noqa: E402
import odebug_mobile  # noqa: E402

TOKEN = "s3cr3t-token"


def get_response(payload):
    encoded = base64.b64encode(payload).decode("ascii")
    lines = [encoded[index:index + 64] for index in range(0, len(encoded), 64)]
    return (
        "OK: file=%d bytes=%d\n-----BEGIN BASE64-----\n%s\n-----END BASE64-----\n"
        % (len(payload), len(payload), "\n".join(lines))
    )


def scan_directory(directory, needle):
    hits = []
    for path in Path(directory).rglob("*"):
        if path.is_file() and needle.encode("utf-8") in path.read_bytes():
            hits.append(str(path))
    return hits


class ScriptedDevice:
    """Loopback TCP server answering AUTH-prefixed commands with canned text."""

    def __init__(self, responder):
        self.responder = responder
        self.received = []
        self._stop = threading.Event()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen(8)
        self.sock.settimeout(0.2)
        self.port = self.sock.getsockname()[1]
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _serve(self):
        while not self._stop.is_set():
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            with conn:
                conn.settimeout(2.0)
                data = b""
                while b"\n" not in data:
                    chunk = conn.recv(4096)
                    if not chunk:
                        break
                    data += chunk
                line = data.decode("utf-8", "replace").strip()
                self.received.append(line)
                parts = line.split(" ", 2)
                command = parts[2] if len(parts) == 3 and parts[0] == "AUTH" else ""
                payload = self.responder(command, line)
                if isinstance(payload, str):
                    payload = payload.encode("utf-8")
                try:
                    conn.sendall(payload + odebug_mobile.END_MARKER)
                except OSError:
                    pass

    def close(self):
        self._stop.set()
        try:
            self.sock.close()
        except OSError:
            pass
        self.thread.join(timeout=2.0)


class ScrubTests(unittest.TestCase):
    def test_auth_prefix_is_always_removed(self):
        self.assertEqual(
            odebug_evidence.scrub_text("AUTH tok123 !screen\nOK"),
            "AUTH *** !screen\nOK",
        )
        self.assertEqual(
            odebug_evidence.scrub_text("auth secret !ps"),
            "AUTH *** !ps",
        )

    def test_standalone_token_is_removed_but_words_survive(self):
        text = "token=ty; security; ty; _ty_; ty"
        self.assertEqual(
            odebug_evidence.scrub_text(text, ["ty"]),
            "token=***; security; ***; _ty_; ***",
        )

    def test_empty_secrets_are_ignored(self):
        self.assertEqual(odebug_evidence.scrub_text("plain text", ["", None]), "plain text")
        self.assertEqual(odebug_evidence.scrub_text(None), "")

    def test_regex_characters_in_token_are_escaped(self):
        self.assertEqual(odebug_evidence.scrub_text("a+b*c then a+b*c", ["a+b*c"]), "*** then ***")


class RecorderTests(unittest.TestCase):
    def test_finalize_writes_grouped_evidence_without_token(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "run1"
            recorder = odebug_evidence.EvidenceRecorder(
                directory,
                host="127.0.0.1",
                console_port=4321,
                daemon_port=4322,
                token=TOKEN,
                clock=lambda: 1000.0,
            )
            recorder.set_identity("screen_contract", "interactionAllowed=YES")
            recorder.record_exchange(
                "console",
                "!tap 180 277",
                "OK: HID 事件已提交",
                ok=True,
                duration_ms=12.6,
            )
            recorder.record_exchange(
                "daemon",
                "!ps odebugd",
                "AUTH %s echoed\npid 123 odebugd" % TOKEN,
                ok=True,
                duration_ms=3.0,
            )
            recorder.record_exchange(
                "console",
                "!screen",
                "",
                ok=False,
                error="timed out waiting for %s" % TOKEN,
            )
            recorder.add_check("screen_changed", True, "before=aa after=bb")
            payload = b"\xff\xd8fake-jpeg-\x00\x01"
            entry = recorder.save_screenshot("Before Shot!", payload)
            self.assertEqual(entry["label"], "Before-Shot")
            self.assertEqual(entry["file"], "screenshots/001-Before-Shot.jpg")
            self.assertEqual(entry["sha256"], hashlib.sha256(payload).hexdigest())
            self.assertFalse(recorder.closed)
            with self.assertRaises(RuntimeError):
                recorder.export_zip()
            manifest = recorder.finalize(exit_code=0)
            self.assertTrue(recorder.closed)

            self.assertEqual(manifest["schema"], "odebug.evidence.v1")
            self.assertEqual(manifest["tool"], "odebug_mobile")
            self.assertFalse(manifest["token_included"])
            self.assertEqual(manifest["ports"], {"console": 4321, "daemon": 4322, "mcp": 8090})
            identity = manifest["groups"]["identity"]
            self.assertEqual(identity["host"], "127.0.0.1")
            self.assertEqual(identity["console_port"], 4321)
            self.assertEqual(identity["daemon_port"], 4322)
            self.assertEqual(identity["screen_contract"], "interactionAllowed=YES")
            results_group = manifest["groups"]["results"]
            self.assertEqual(results_group["file"], "results/results.json")
            self.assertEqual(results_group["exit_code"], 0)
            self.assertTrue(results_group["ok"])
            self.assertEqual(results_group["command_count"], 3)
            self.assertEqual(results_group["check_count"], 1)
            self.assertEqual(results_group["checks"][0]["name"], "screen_changed")
            self.assertEqual(manifest["groups"]["logs"]["command_count"], 3)
            shots = manifest["groups"]["screenshots"]
            self.assertEqual(shots["count"], 1)
            self.assertEqual(shots["items"][0]["file"], "screenshots/001-Before-Shot.jpg")
            self.assertEqual((directory / shots["items"][0]["file"]).read_bytes(), payload)

            on_disk = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
            self.assertEqual(on_disk, manifest)
            results = json.loads((directory / "results" / "results.json").read_text(encoding="utf-8"))
            self.assertEqual(results["exit_code"], 0)
            self.assertEqual(len(results["commands"]), 3)
            self.assertEqual(results["commands"][0]["command"], "!tap 180 277")
            self.assertEqual(results["commands"][0]["duration_ms"], 12)
            self.assertEqual(results["commands"][1]["response_excerpt"], "AUTH *** echoed\npid 123 odebugd")
            self.assertEqual(results["commands"][2]["error"], "timed out waiting for ***")
            self.assertFalse(results["commands"][2]["ok"])
            lines = (directory / "results" / "commands.jsonl").read_text(encoding="utf-8").splitlines()
            self.assertEqual([json.loads(line)["seq"] for line in lines], [1, 2, 3])
            console_log = (directory / "logs" / "console.log").read_text(encoding="utf-8")
            self.assertIn("> !tap 180 277\nOK: HID 事件已提交", console_log)
            self.assertIn("> !screen", console_log)
            daemon_log = (directory / "logs" / "daemon.log").read_text(encoding="utf-8")
            self.assertIn("> !ps odebugd", daemon_log)
            self.assertIn("AUTH *** echoed", daemon_log)
            self.assertEqual(scan_directory(directory, TOKEN), [])

            archive_path = recorder.export_zip(Path(tmp) / "run1.zip")
            with zipfile.ZipFile(archive_path) as archive:
                names = sorted(archive.namelist())
                self.assertIn("manifest.json", names)
                self.assertIn("results/results.json", names)
                self.assertIn("results/commands.jsonl", names)
                self.assertIn("logs/console.log", names)
                self.assertIn("logs/daemon.log", names)
                self.assertIn("screenshots/001-Before-Shot.jpg", names)
                for name in names:
                    self.assertNotIn(TOKEN.encode("utf-8"), archive.read(name), name)

    def test_export_inside_directory_does_not_include_itself(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "run"
            recorder = odebug_evidence.EvidenceRecorder(
                directory, host="h", console_port=1, daemon_port=2, clock=lambda: 5.0
            )
            recorder.finalize(exit_code=1, error="boom")
            archive_path = recorder.export_zip(directory / "bundle.zip")
            with zipfile.ZipFile(archive_path) as archive:
                self.assertNotIn("bundle.zip", archive.namelist())
            self.assertTrue((directory / "bundle.zip").exists())

    def test_invalid_channel_and_payload_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            recorder = odebug_evidence.EvidenceRecorder(
                Path(tmp) / "run", host="h", console_port=1, daemon_port=2
            )
            with self.assertRaises(ValueError):
                recorder.record_exchange("serial", "x", "y")
            with self.assertRaises(TypeError):
                recorder.save_screenshot("shot", "not-bytes")


class CommandTests(unittest.TestCase):
    def test_doctor_success_writes_sanitized_evidence_and_zip(self):
        def responder(command, line):
            if command == "!screen":
                return "OK: screen\ninteractionAllowed=YES\n"
            if command == "!hid status":
                return "OK: hid\ntouchscreenService=YES\nsenderID=77\n"
            if command == "!ps odebugd":
                return "OK: 123 odebugd\n"
            return "FAIL unknown"

        server = ScriptedDevice(responder)
        try:
            with tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp) / "evidence"
                archive = Path(tmp) / "evidence.zip"
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    code = odebug_mobile.main(
                        [
                            "--host", "127.0.0.1",
                            "--console-port", str(server.port),
                            "--daemon-port", str(server.port),
                            "--token", TOKEN,
                            "--timeout", "3",
                            "--evidence-dir", str(directory),
                            "--evidence-zip", str(archive),
                            "doctor",
                        ]
                    )
                self.assertEqual(code, 0)
                text = output.getvalue()
                self.assertIn("OpenDebug 连接检查（只读）", text)
                self.assertIn("[通过] 4321 插件控制台 !screen", text)
                self.assertIn("[通过] 4322 守护进程 !ps odebugd", text)
                self.assertIn("结论：连接正常", text)
                self.assertIn("证据已保存", text)
                self.assertIn("证据压缩包", text)
                manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
                self.assertFalse(manifest["token_included"])
                identity = manifest["groups"]["identity"]
                self.assertEqual(identity["screen_contract"], "interactionAllowed=YES")
                self.assertEqual(identity["hid_status"], "touchscreenService=YES")
                self.assertTrue(identity["daemon_process_running"])
                results = manifest["groups"]["results"]
                self.assertEqual(results["exit_code"], 0)
                self.assertTrue(results["ok"])
                self.assertEqual(results["command_count"], 3)
                self.assertEqual(results["check_count"], 3)
                self.assertTrue(all(check["ok"] for check in results["checks"]))
                self.assertEqual(len(server.received), 3)
                self.assertTrue(all(line.startswith("AUTH " + TOKEN + " ") for line in server.received))
                self.assertEqual(scan_directory(directory, TOKEN), [])
                self.assertTrue(archive.exists())
                with zipfile.ZipFile(archive) as bundle:
                    self.assertIn("manifest.json", bundle.namelist())
                    for name in bundle.namelist():
                        self.assertNotIn(TOKEN.encode("utf-8"), bundle.read(name), name)
        finally:
            server.close()

    def test_doctor_failure_reports_failed_checks_and_exit_code(self):
        server = ScriptedDevice(lambda command, line: "FAIL: service unavailable")
        try:
            with tempfile.TemporaryDirectory() as tmp:
                directory = Path(tmp) / "evidence"
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    code = odebug_mobile.main(
                        [
                            "--host", "127.0.0.1",
                            "--console-port", str(server.port),
                            "--daemon-port", str(server.port),
                            "--token", TOKEN,
                            "--timeout", "3",
                            "--evidence-dir", str(directory),
                            "doctor",
                        ]
                    )
                self.assertEqual(code, 1)
                text = output.getvalue()
                self.assertIn("[失败]", text)
                self.assertIn("存在失败项", text)
                manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
                results = manifest["groups"]["results"]
                self.assertEqual(results["exit_code"], 1)
                self.assertFalse(results["ok"])
                self.assertEqual(results["check_count"], 3)
                self.assertTrue(all(not check["ok"] for check in results["checks"]))
                self.assertFalse(manifest["groups"]["identity"]["daemon_process_running"])
        finally:
            server.close()

    def test_tap_verify_records_before_after_screenshots_and_check(self):
        shots = [b"\xff\xd8first-frame", b"\xff\xd8second-frame-changed"]
        state = {"index": 0}

        def responder(command, line):
            if command.startswith("!shot "):
                return "OK: screenshot 已保存 /tmp/ODebugShot.jpg\n"
            if command.startswith("!get "):
                payload = shots[min(state["index"], len(shots) - 1)]
                state["index"] += 1
                return get_response(payload)
            if command == "!tap 180 277":
                return "OK: HID 事件已提交\n"
            return "FAIL unknown"

        server = ScriptedDevice(responder)
        try:
            with tempfile.TemporaryDirectory() as tmp:
                args = odebug_mobile.build_parser().parse_args(
                    [
                        "--host", "127.0.0.1",
                        "--console-port", str(server.port),
                        "--daemon-port", str(server.port),
                        "--token", TOKEN,
                        "--timeout", "3",
                        "tap", "180", "277", "--verify", "--settle", "0",
                    ]
                )
                recorder = odebug_evidence.EvidenceRecorder(
                    Path(tmp) / "evidence",
                    host=args.host,
                    console_port=args.console_port,
                    daemon_port=args.daemon_port,
                    token=args.token,
                )
                client = odebug_mobile.MobileClient(args, recorder=recorder)
                output = io.StringIO()
                with contextlib.redirect_stdout(output):
                    code = args.func(client, args)
                self.assertEqual(code, 0)
                text = output.getvalue()
                self.assertIn("verify: screen changed=YES", text)
                manifest = recorder.finalize(exit_code=code)
                shots_group = manifest["groups"]["screenshots"]
                self.assertEqual(shots_group["count"], 2)
                self.assertEqual([item["label"] for item in shots_group["items"]], ["before", "after"])
                for item, payload in zip(shots_group["items"], shots):
                    self.assertEqual(item["sha256"], hashlib.sha256(payload).hexdigest())
                    self.assertEqual((recorder.directory / item["file"]).read_bytes(), payload)
                checks = manifest["groups"]["results"]["checks"]
                self.assertEqual(checks[0]["name"], "screen_changed")
                self.assertTrue(checks[0]["ok"])
                recorded = json.loads((recorder.directory / "results" / "results.json").read_text(encoding="utf-8"))
                commands = [event["command"] for event in recorded["commands"]]
                self.assertEqual(
                    commands,
                    [
                        "!shot /tmp/ODebugShot.jpg",
                        "!get /tmp/ODebugShot.jpg 4194304",
                        "!tap 180 277",
                        "!shot /tmp/ODebugShot.jpg",
                        "!get /tmp/ODebugShot.jpg 4194304",
                    ],
                )
                self.assertEqual(
                    [event["channel"] for event in recorded["commands"]],
                    ["console", "daemon", "console", "console", "daemon"],
                )
                self.assertEqual(scan_directory(recorder.directory, TOKEN), [])
        finally:
            server.close()

    def test_tap_verify_unchanged_screen_records_failed_check(self):
        frame = b"\xff\xd8same-frame"

        def responder(command, line):
            if command.startswith("!shot "):
                return "OK: screenshot 已保存 /tmp/ODebugShot.jpg\n"
            if command.startswith("!get "):
                return get_response(frame)
            if command.startswith("!tap "):
                return "OK: HID 事件已提交\n"
            return "FAIL unknown"

        server = ScriptedDevice(responder)
        try:
            with tempfile.TemporaryDirectory() as tmp:
                args = odebug_mobile.build_parser().parse_args(
                    [
                        "--console-port", str(server.port),
                        "--daemon-port", str(server.port),
                        "--token", TOKEN,
                        "--timeout", "3",
                        "tap", "10", "20", "--verify", "--settle", "0",
                    ]
                )
                recorder = odebug_evidence.EvidenceRecorder(
                    Path(tmp) / "evidence", host=args.host,
                    console_port=args.console_port, daemon_port=args.daemon_port, token=args.token,
                )
                client = odebug_mobile.MobileClient(args, recorder=recorder)
                with contextlib.redirect_stdout(io.StringIO()):
                    code = args.func(client, args)
                self.assertEqual(code, 0)
                manifest = recorder.finalize(exit_code=code)
                check = manifest["groups"]["results"]["checks"][0]
                self.assertEqual(check["name"], "screen_changed")
                self.assertFalse(check["ok"])
        finally:
            server.close()

    def test_evidence_zip_without_directory_is_rejected(self):
        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            code = odebug_mobile.main(["--token", "x", "--evidence-zip", "/tmp/never.zip", "screen"])
        self.assertEqual(code, 1)
        self.assertIn("--evidence-zip requires --evidence-dir", stderr.getvalue())

    def test_chinese_help_lists_all_subcommands_and_flags(self):
        parser = odebug_mobile.build_parser()
        help_text = parser.format_help()
        for expected in (
            "用法：",
            "OpenDebug 电脑端工具",
            "位置参数",
            "选项",
            "只读连接检查",
            "--evidence-dir",
            "--evidence-zip",
            "不会写入证据包",
            "显示本帮助并退出",
        ):
            self.assertIn(expected, help_text)
        subparsers = [
            action for action in parser._actions if isinstance(action, odebug_mobile.argparse._SubParsersAction)
        ][0].choices
        self.assertEqual(
            sorted(subparsers),
            sorted(
                [
                    "raw-console", "raw-daemon", "open", "screen", "hid-status", "shot",
                    "get", "tap", "swipe", "long", "drag", "text", "key", "doctor", "smoke",
                ]
            ),
        )
        tap_help = subparsers["tap"].format_help()
        self.assertIn("用法：", tap_help)
        self.assertIn("横坐标", tap_help)
        self.assertIn("操作前后各截一张图", tap_help)
        doctor_help = subparsers["doctor"].format_help()
        self.assertIn("只读连接检查", doctor_help)
        shot_help = subparsers["shot"].format_help()
        self.assertIn("保存到电脑的路径", shot_help)
        text_help = subparsers["text"].format_help()
        self.assertIn("向当前焦点输入文本", text_help)
        self.assertIn("不能含换行或 NUL", text_help)
        key_help = subparsers["key"].format_help()
        self.assertIn("发送特殊按键", key_help)
        self.assertIn("不能含空白", key_help)


if __name__ == "__main__":
    unittest.main(verbosity=2)

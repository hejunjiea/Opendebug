#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_replica_guard.py"
sys.path.insert(0, str(ROOT / "tools"))
import odebug_replica_guard


class GuardTests(unittest.TestCase):
    def test_dry_run(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "report.json"
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--host", "127.0.0.1",
                    "--name", "replica",
                    "--path", "/var/jb/Library/MobileSubstrate/DynamicLibraries/Replica.dylib",
                    "--auto-rescue",
                    "--dry-run",
                    "--out", str(out),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text())
            self.assertEqual(report["status"], "dry-run")
            self.assertIn("!replica begin", result.stdout)
            self.assertIn("!rescue plan quarantine", result.stdout)

    def test_dry_run_plans_postinst_mode_and_single_respring(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "report.json"
            package = Path(directory) / "package.deb"
            package.write_bytes(b"x")
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--host", "127.0.0.1",
                    "--name", "replica",
                    "--path", "/var/jb/Library/MobileSubstrate/DynamicLibraries/Replica.dylib",
                    "--deb", str(package),
                    "--verification-mode", "replica-enable",
                    "--respring-after-install",
                    "--dry-run",
                    "--out", str(out),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("write postinst marker replica-enable", result.stdout)
            self.assertIn("!dpkg <uploaded-device-path>", result.stdout)
            self.assertIn("!safe respring", result.stdout)

    def test_unconfirmed_install_stops_without_respring_or_finish(self):
        for reply in ("", "⏱ 超时", "退出码=01\n", "退出码=1\n退出码=0\n"):
            with self.subTest(reply=reply), tempfile.TemporaryDirectory() as temporary:
                out = Path(temporary) / "report.json"
                args = ["guard", "--host", "127.0.0.1", "--name", "replica", "--path",
                        "/var/jb/Replica.dylib", "--deb", str(Path(temporary) / "package.deb"),
                        "--respring-after-install", "--watch-seconds", "0", "--out", str(out)]
                with mock.patch.object(sys, "argv", args), mock.patch.object(
                    odebug_replica_guard, "load_token", return_value="fixture"
                ), mock.patch.object(
                    odebug_replica_guard, "resolve_jbroot", return_value="/var/jb"
                ), mock.patch.object(
                    odebug_replica_guard, "upload_deb", return_value="/var/tmp/package.deb"
                ), mock.patch.object(
                    odebug_replica_guard, "command", side_effect=["✅ begin", reply, "✅ respring", "✅ finish"]
                ) as command:
                    self.assertEqual(odebug_replica_guard.main(), 1)
                self.assertEqual([x.args[3] for x in command.call_args_list],
                                 ["!replica begin replica /var/jb/Replica.dylib", "!dpkg /var/tmp/package.deb"])
                report = json.loads(out.read_text())
                self.assertEqual(report["status"], "failed")
                self.assertEqual(report["installReply"], reply)
                self.assertIn("failureReason", report)

    def test_confirmed_install_advances_once_and_waits_for_daemon_deadline(self):
        args = ["guard", "--host", "127.0.0.1", "--name", "replica", "--path",
                "/var/jb/Replica.dylib", "--deb", "package.deb",
                "--respring-after-install", "--watch-seconds", "0"]
        with mock.patch.object(sys, "argv", args), mock.patch.object(
            odebug_replica_guard, "load_token", return_value="fixture"
        ), mock.patch.object(
            odebug_replica_guard, "resolve_jbroot", return_value="/var/jb"
        ), mock.patch.object(
            odebug_replica_guard, "upload_deb", return_value="/var/tmp/package.deb"
        ), mock.patch.object(
            odebug_replica_guard, "command",
            side_effect=["✅ begin", "退出码=0\ninstalled", "✅ respring", "✅ finish"]
        ) as command:
            self.assertEqual(odebug_replica_guard.main(), 0)
        self.assertEqual([x.args[3] for x in command.call_args_list],
                         ["!replica begin replica /var/jb/Replica.dylib",
                          "!dpkg /var/tmp/package.deb", "!safe respring", "!replica finish"])
        self.assertGreater(command.call_args_list[1].kwargs["idle_timeout"], 120)

    def test_install_and_marker_share_one_jbroot_lookup(self):
        root = "/var/containers/Bundle/Application/.jbroot-TEST"
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp) / "package.deb"
            package.write_bytes(b"package fixture")
            args = ["guard", "--host", "127.0.0.1", "--name", "replica",
                    "--path", "/var/jb/Replica.dylib", "--deb", str(package),
                    "--verification-mode", "replica-enable", "--watch-seconds", "0"]
            with mock.patch.object(sys, "argv", args), mock.patch.object(
                odebug_replica_guard, "load_token", return_value="fixture"
            ), mock.patch.object(
                odebug_replica_guard, "resolve_jbroot", return_value=root
            ) as resolve, mock.patch.object(
                odebug_replica_guard, "upload_bytes", side_effect=lambda _host, _port, _token, _data, path, **_options: path
            ) as upload, mock.patch.object(
                odebug_replica_guard, "command", side_effect=["✅ begin", "退出码=0\ninstalled", "✅ finish"]
            ):
                self.assertEqual(odebug_replica_guard.main(), 0)
        resolve.assert_called_once_with("127.0.0.1", 4322, "fixture")
        self.assertTrue(upload.call_args_list[0].args[4].startswith(root + "/var/tmp/"))
        self.assertEqual(upload.call_args_list[1].args[4],
                         root + "/var/mobile/TOJBReplica/.verification-mode")

    def test_complete_guard_reply_stops_at_end_of_frame(self):
        sock = mock.Mock()
        sock.recv.side_effect = [b"\xe9\x80\x80\xe5\x87\xba\xe7\xa0\x81=0\n__ODEBUG_", b"END__\n", AssertionError("read after frame")]
        self.assertEqual(odebug_replica_guard.receive_reply(sock, 10), "退出码=0\n")

    def test_springboard_status_pid_matches_daemon_and_legacy_formats(self):
        for line in ("SpringBoard 进程ID: 52575", "SpringBoard pid: 52575",
                     "  SpringBoard PID： 52575\r"):
            with self.subTest(line=line):
                status = "===== ODebug 安全模式 =====\n" + line + "\n"
                match = odebug_replica_guard.SPRINGBOARD_RE.search(status)
                self.assertIsNotNone(match)
                self.assertEqual(int(match.group(1)), 52575)
        for line in ("Other SpringBoard pid: 42", "SpringBoard 进程ID: -1",
                     "SpringBoard pid: 0", "SpringBoard pid: 42 log"):
            self.assertIsNone(odebug_replica_guard.SPRINGBOARD_RE.search(line), line)

    def test_status_only_reads_one_frame_without_batch_commands(self):
        reply = "jbroot: /var/jb\n  当前: 不存在 ⇒ 正常注入\nSpringBoard 进程ID: 71\n"
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "status.json"
            args = ["guard", "--host", "127.0.0.1", "--status-only", "--out", str(out)]
            with mock.patch.object(sys, "argv", args), mock.patch.object(
                odebug_replica_guard, "load_token", return_value="fixture"
            ), mock.patch.object(odebug_replica_guard, "command", return_value=reply) as command:
                self.assertEqual(odebug_replica_guard.main(), 0)
            self.assertEqual([entry.args[3] for entry in command.call_args_list], ["!safe status"])
            data = json.loads(out.read_text())
        self.assertEqual(data["springBoardPID"], 71)
        self.assertEqual(data["jbroot"], "/var/jb")
        self.assertFalse(data["safeMode"])

    def test_status_only_reports_expected_pid_match_and_mismatch(self):
        reply = "jbroot: /var/jb\n  当前: 不存在 ⇒ 正常注入\nSpringBoard 进程ID: 71\n"
        for target, expected_code in [(71, 0), (72, 1)]:
            with self.subTest(target=target), tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "status.json"
                args = ["guard", "--host", "127.0.0.1", "--status-only",
                        "--expect-springboard-pid", str(target), "--out", str(out)]
                with mock.patch.object(sys, "argv", args), mock.patch.object(
                    odebug_replica_guard, "load_token", return_value="fixture"
                ), mock.patch.object(odebug_replica_guard, "command", return_value=reply) as command:
                    self.assertEqual(odebug_replica_guard.main(), expected_code)
                command.assert_called_once()
                report = json.loads(out.read_text())
                self.assertEqual(report["springBoardPID"], 71)
                self.assertEqual(report["expectedSpringBoardPID"], target)
                self.assertEqual(report["springBoardPIDMatches"], expected_code == 0)

    def test_expect_pid_is_rejected_before_connecting_on_invalid_use(self):
        for tail in (["--status-only", "--expect-springboard-pid", "0"],
                     ["--name", "demo", "--path", "/some/path", "--expect-springboard-pid", "71"]):
            with self.subTest(tail=tail), mock.patch.object(
                sys, "argv", ["guard", "--host", "localhost", *tail]
            ), mock.patch.object(odebug_replica_guard, "command") as command:
                self.assertEqual(odebug_replica_guard.main(), 2)
                command.assert_not_called()

    def test_status_only_compares_full_baseline_with_one_query(self):
        baseline = {"format": "odebug-replica-guard-status-v1",
                    "jbroot": "/var/jb", "springBoardPID": 71, "safeMode": False,
                    "privateNote": "fixture metadata must not be echoed"}
        for root, pid, mode, expected in [
            ("/var/jb", 71, "不存在", []),
            ("/var/other", 72, "存在", ["jbroot", "springBoardPID", "safeMode"]),
        ]:
            with self.subTest(root=root), tempfile.TemporaryDirectory() as directory:
                source = Path(directory) / "baseline.json"
                out = Path(directory) / "observed.json"
                source.write_text(json.dumps(baseline))
                reply = f"jbroot: {root}\n  当前: {mode} ⇒ 状态\nSpringBoard 进程ID: {pid}\n"
                argv = ["guard", "--host", "localhost", "--status-only",
                        "--expect-status", str(source), "--out", str(out)]
                with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    odebug_replica_guard, "load_token", return_value="fixture"
                ), mock.patch.object(odebug_replica_guard, "command", return_value=reply) as command:
                    self.assertEqual(odebug_replica_guard.main(), int(bool(expected)))
                command.assert_called_once()
                report = json.loads(out.read_text())
                self.assertEqual(report["statusMatches"], not expected)
                self.assertEqual(report["expectedStatus"],
                                 {"jbroot": "/var/jb", "springBoardPID": 71, "safeMode": False})
                self.assertNotIn(baseline["privateNote"], out.read_text())
                self.assertEqual(report["statusMismatches"], expected)
                self.assertEqual(json.loads(source.read_text()), baseline)

    def test_status_only_preserves_baseline_and_stops_on_bad_input(self):
        good = {"format": "odebug-replica-guard-status-v1",
                "jbroot": "/var/jb", "springBoardPID": 71, "safeMode": False}
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "baseline.json"
            out = Path(directory) / "observed.json"
            for payload, destination in [(good, source), ({**good, "springBoardPID": True}, out)]:
                source.write_text(json.dumps(payload))
                argv = ["guard", "--host", "localhost", "--status-only",
                        "--expect-status", str(source), "--out", str(destination)]
                with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    odebug_replica_guard, "command"
                ) as command:
                    self.assertNotEqual(odebug_replica_guard.main(), 0)
                command.assert_not_called()
                self.assertEqual(json.loads(source.read_text()), payload)

    def test_status_only_rejects_install_before_connecting(self):
        argv = ["guard", "--host", "127.0.0.1", "--status-only", "--deb", "probe.deb"]
        with mock.patch.object(sys, "argv", argv), mock.patch.object(
            odebug_replica_guard, "command"
        ) as command:
            self.assertEqual(odebug_replica_guard.main(), 2)
        command.assert_not_called()

    def test_status_only_rejects_missing_marker_state(self):
        argv = ["guard", "--host", "127.0.0.1", "--status-only"]
        with mock.patch.object(sys, "argv", argv), mock.patch.object(
            odebug_replica_guard, "load_token", return_value="fixture"
        ), mock.patch.object(odebug_replica_guard, "command",
                              return_value="jbroot: /var/jb\nSpringBoard pid: 71\n"):
            self.assertEqual(odebug_replica_guard.main(), 1)

    def test_plugin_outage_keeps_its_own_grace_timer(self):
        for availability, mode, reason in [
            ([False, False, False, False], "不存在", "plugin-port-offline"),
            ([False, True, False, True], "不存在", None),
            ([False, False, False, False], "存在", None),
        ]:
            with self.subTest(availability=availability, mode=mode), tempfile.TemporaryDirectory() as directory:
                out = Path(directory) / "report.json"
                argv = ["guard", "--host", "localhost", "--name", "test", "--path", "/fixture",
                        "--watch-seconds", "4", "--sample-seconds", "1", "--offline-grace", "2",
                        "--out", str(out)]
                now = [100.0]

                def advance(seconds):
                    now[0] += seconds

                def reply(_host, _port, _token, text, **_options):
                    if text in ("!replica begin test /fixture", "!replica finish"):
                        return "✅"
                    self.assertEqual(text, "!safe status")
                    return f"SpringBoard 进程ID: 71\n  当前: {mode}\n"

                with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    odebug_replica_guard, "load_token", return_value="fixture"
                ), mock.patch.object(odebug_replica_guard, "command", side_effect=reply), mock.patch.object(
                    odebug_replica_guard, "port_open", side_effect=availability
                ), mock.patch.object(odebug_replica_guard, "mcp_healthy", return_value=True), mock.patch.object(
                    odebug_replica_guard.time, "time", side_effect=lambda: now[0]
                ), mock.patch.object(odebug_replica_guard.time, "monotonic", side_effect=lambda: now[0]), mock.patch.object(
                    odebug_replica_guard.time, "sleep", side_effect=advance
                ):
                    self.assertEqual(odebug_replica_guard.main(), int(reason is not None))
                saved = json.loads(out.read_text())
                self.assertEqual(saved["failureReason"], reason)
                self.assertFalse(saved["rescued"])
                if reason:
                    self.assertEqual(len(saved["samples"]), 3)

    def test_monitor_keeps_incomplete_status_out_of_rescue(self):
        with tempfile.TemporaryDirectory() as td:
            out = Path(td) / "report.json"
            argv = ["guard", "--host", "localhost", "--name", "test", "--path", "/fixture",
                    "--watch-seconds", "1", "--auto-rescue", "--out", str(out)]
            now = [100.0]
            with mock.patch.object(sys, "argv", argv), mock.patch.object(
                odebug_replica_guard, "load_token", return_value="fixture"
            ), mock.patch.object(
                odebug_replica_guard, "command", side_effect=["✅", "✅", "❌ 认证失败"]
            ) as command, mock.patch.object(
                odebug_replica_guard, "port_open", return_value=True
            ) as probe, mock.patch.object(odebug_replica_guard, "mcp_healthy", return_value=True), mock.patch.object(
                odebug_replica_guard.time, "monotonic", side_effect=lambda: now[0]
            ), mock.patch.object(
                odebug_replica_guard.time, "sleep", side_effect=lambda sec: now.__setitem__(0, now[0] + sec)
            ):
                self.assertEqual(odebug_replica_guard.main(), 1)
            data = json.loads(out.read_text())
            self.assertEqual(data["failureReason"], "invalid-daemon-status")
            self.assertFalse(data["rescued"])
            self.assertEqual([entry.args[3] for entry in command.call_args_list],
                             ["!replica begin test /fixture", "!replica finish", "!safe status"])
            probe.assert_not_called()

    def test_failed_rescue_reply_is_not_reported_as_recovered(self):
        outcomes = [
            ("❌ rescue plan expired", False),
            ('⚠️ rescue plan plan-1 已执行: reboot not started\n{"id":"plan-1","status":"applied"}', False),
            ('✅ rescue plan plan-1 已执行: fixture\n{"id":"other","status":"applied"}', False),
            ('✅ rescue plan plan-1 已执行: fixture\n{"id":"plan-1","status":"applied"}', True),
        ]
        for apply_reply, recovered in outcomes:
            with self.subTest(recovered=recovered, reply=apply_reply), tempfile.TemporaryDirectory() as td:
                out = Path(td) / "out.json"
                argv = ["guard", "--host", "localhost", "--name", "test", "--path", "/fixture",
                        "--watch-seconds", "3", "--sample-seconds", "1", "--pid-change-limit", "1",
                        "--auto-rescue", "--out", str(out)]
                now = [100.0]
                with mock.patch.object(sys, "argv", argv), mock.patch.object(
                    odebug_replica_guard, "load_token", return_value="fixture"
                ), mock.patch.object(odebug_replica_guard, "command", side_effect=[
                    "✅", "✅", "SpringBoard 进程ID: 71\n  当前: 不存在",
                    "SpringBoard 进程ID: 72\n  当前: 不存在",
                    '✅\n{"id":"plan-1","status":"pending"}', apply_reply,
                ]) as command, mock.patch.object(
                    odebug_replica_guard, "port_open", return_value=True
                ), mock.patch.object(odebug_replica_guard, "mcp_healthy", return_value=True), mock.patch.object(
                    odebug_replica_guard.time, "monotonic", side_effect=lambda: now[0]
                ), mock.patch.object(
                    odebug_replica_guard.time, "sleep", side_effect=lambda sec: now.__setitem__(0, now[0] + sec)
                ):
                    self.assertEqual(odebug_replica_guard.main(), 1)
                data = json.loads(out.read_text())
                self.assertEqual(data["rescueApplyReply"], apply_reply)
                self.assertEqual(data["rescued"], recovered)
                self.assertEqual([c.args[3] for c in command.call_args_list].count("!rescue apply plan-1"), 1)

    def test_guard_rejects_unframed_reply(self):
        sock = mock.Mock()
        sock.recv.side_effect = [b"partial reply", b""]
        with self.assertRaisesRegex(ValueError, "without __ODEBUG_END__"):
            odebug_replica_guard.receive_reply(sock, 10)

    def test_upload_uses_current_jbroot_temp_view_and_marker_framing(self):
        class FakeSocket:
            def __init__(self):
                self.sent = []
                self.last_command = b""

            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

            def settimeout(self, _timeout):
                pass

            def recv(self, _size):
                if not self.last_command:
                    return b"ODebug banner\n"
                if b" !pute " in self.last_command:
                    return "✅ upload ready\n__ODEBUG_END__\n".encode()
                return "已追加 1 字节\n__ODEBUG_END__\n".encode()

            def sendall(self, data):
                self.sent.append(data)
                self.last_command = data

        fake = FakeSocket()
        calls = []

        def fake_command(_host, _port, _token, text, **_kwargs):
            calls.append(text)
            if text == "!safe status":
                return "jbroot: /var/containers/Bundle/Application/.jbroot-TEST\n"
            if text.startswith("!ls "):
                put = next(x for x in fake.sent if b" !putb " in x)
                path = put.decode().split(" !putb ", 1)[1].split(" ", 1)[0]
                return f"{path}  [file 755 40960B 0:0]\n共 1 项\n"
            raise AssertionError(text)

        with tempfile.NamedTemporaryFile(suffix=".deb") as package:
            package.write(b"x" * (40 * 1024))
            package.flush()
            with mock.patch.object(
                odebug_replica_guard, "command", side_effect=fake_command
            ), mock.patch.object(
                odebug_replica_guard.socket,
                "create_connection",
                return_value=fake,
            ):
                path = odebug_replica_guard.upload_deb(
                    "127.0.0.1", 4322, "token", Path(package.name)
                )

        self.assertTrue(
            path.startswith(
                "/var/containers/Bundle/Application/.jbroot-TEST/var/tmp/"
            )
        )
        self.assertTrue(any("!pute " in text for text in calls) is False)
        self.assertTrue(calls[-1].startswith("!ls "))

    def test_verification_marker_is_staged_inside_active_jbroot(self):
        uploaded = []

        def fake_upload(
            _host, _port, _token, data, filename
        ):
            uploaded.append((data, filename))
            if filename.startswith("/"):
                return filename
            return (
                "/var/containers/Bundle/Application/.jbroot-TEST/"
                f"var/tmp/{filename}"
            )

        def fake_command(_host, _port, _token, text, **_kwargs):
            if text == "!safe status":
                return "jbroot: /var/containers/Bundle/Application/.jbroot-TEST\n"
            if text.startswith("!ls "):
                return "odebug marker ready\n"
            raise AssertionError(text)

        with mock.patch.object(
            odebug_replica_guard, "upload_bytes", side_effect=fake_upload
        ), mock.patch.object(
            odebug_replica_guard, "command", side_effect=fake_command
        ):
            marker = odebug_replica_guard.upload_verification_mode(
                "127.0.0.1", 4322, "token", "replica-enable"
            )

        self.assertEqual(
            marker,
            "/var/containers/Bundle/Application/.jbroot-TEST/"
            "var/mobile/TOJBReplica/.verification-mode",
        )
        self.assertEqual(uploaded[0][0], b"replica-enable\n")


if __name__ == "__main__":
    unittest.main()

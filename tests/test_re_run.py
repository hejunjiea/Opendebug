#!/usr/bin/env python3

import json
import base64
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import odebug_re_run
from odebug_re_run import (
    validate_evidence_chunk,
    validate_evidence_document,
    validate_evidence_identity,
)

TOOL = ROOT / "tools" / "odebug_re_run.py"


class RunTests(unittest.TestCase):
    def test_begin_failure_stops_before_commands_or_end(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scenario_path = root / "scenario.json"
            scenario_path.write_text(json.dumps({
                "name": "new-run",
                "steps": ["!re module TrollOpen"],
            }), encoding="utf-8")
            out_dir = root / "out"
            args = mock.Mock(
                scenario=scenario_path, host="device", port=4321,
                token_file=None, token_env="TOKEN", timeout=1,
                idle_timeout=0.1, retry_seconds=0, out_dir=out_dir,
                dry_run=False,
            )
            args.token_file = None
            begin_reply = "❌ 证据会话已在进行: /tmp/old-session.json"
            with mock.patch.object(odebug_re_run, "parse_args", return_value=args), \
                 mock.patch.object(odebug_re_run, "token_from_args", return_value="t"), \
                 mock.patch.object(odebug_re_run, "send_command", return_value=begin_reply) as send:
                self.assertEqual(odebug_re_run.main(), 1)
            self.assertEqual(send.call_count, 1)
            self.assertEqual(send.call_args.args[3], "!re evidence begin new-run")
            transcript = json.loads((out_dir / "transcript.json").read_text())
            self.assertIn("evidence begin failed", transcript["error"])
            self.assertEqual(len(transcript["transcript"]), 1)

    def test_rejected_scenario_command_stops_before_evidence_end(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scenario_path = root / "scenario.json"
            scenario_path.write_text(json.dumps({
                "name": "trace-run",
                "steps": ["!re trace add MissingClass missingSelector"],
            }), encoding="utf-8")
            out_dir = root / "out"
            args = mock.Mock(
                scenario=scenario_path, host="device", port=4321,
                token_file=None, token_env="TOKEN", timeout=1,
                idle_timeout=0.1, retry_seconds=0, out_dir=out_dir,
                dry_run=False,
            )
            args.token_file = None
            replies = [
                "✅ 证据会话已开始 文件: /tmp/current.json",
                "❌ MissingClass 没有实例方法 missingSelector",
            ]
            with mock.patch.object(odebug_re_run, "parse_args", return_value=args), \
                 mock.patch.object(odebug_re_run, "token_from_args", return_value="t"), \
                 mock.patch.object(odebug_re_run, "send_command", side_effect=replies) as send:
                self.assertEqual(odebug_re_run.main(), 1)
            self.assertEqual(send.call_count, 2)
            self.assertEqual(send.call_args_list[-1].args[3],
                             "!re trace add MissingClass missingSelector")
            transcript = json.loads((out_dir / "transcript.json").read_text())
            self.assertIn("device rejected scenario command", transcript["error"])

    def test_format_error_and_fail_prefix_are_device_rejections(self):
        self.assertTrue(
            odebug_re_run.command_reply_is_error("!ps SpringBoard", "格式错\n")
        )
        self.assertTrue(
            odebug_re_run.command_reply_is_error(
                "!re trace add X y:", "FAIL: X 没有实例方法 y:\n"
            )
        )
        self.assertFalse(
            odebug_re_run.command_reply_is_error(
                "!cat /tmp/evidence.json", "格式错\nFAIL: logged text\n"
            )
        )

    def test_per_step_timeout_is_preserved_in_plan(self):
        plan = odebug_re_run.scenario_commands(
            {
                "steps": [
                    {
                        "command": "!re evidence crash 5",
                        "timeout": 75,
                    }
                ]
            }
        )
        self.assertEqual(plan[0]["timeout"], 75.0)

    def test_current_run_path_and_stat_metadata_must_match(self):
        path = "/tmp/20261124-010203-menu.json"
        stat = {"path": path, "size": 120, "modifiedAt": "2026-11-24T01:02:03Z"}
        self.assertEqual(validate_evidence_identity(path, path, stat), 120)

    def test_rejects_different_path_from_end_or_stat(self):
        path = "/tmp/20261124-010203-menu.json"
        stat = {"path": path, "size": 120, "modifiedAt": "2026-11-24T01:02:03Z"}
        with self.assertRaisesRegex(ValueError, "path changed"):
            validate_evidence_identity(path, "/tmp/old.json", stat)
        stat["path"] = "/tmp/old.json"
        with self.assertRaisesRegex(ValueError, "stat returned a different"):
            validate_evidence_identity(path, path, stat)

    def test_rejects_missing_stat_timestamp(self):
        with self.assertRaisesRegex(ValueError, "modifiedAt"):
            validate_evidence_identity(
                "/tmp/current.json", "/tmp/current.json",
                {"path": "/tmp/current.json", "size": 0},
            )

    def test_receive_reply_stops_at_protocol_end_marker(self):
        left, right = socket.socketpair()
        try:
            right.sendall(b"banner\nresult\n__ODEBUG_END__\nstale")
            right.shutdown(socket.SHUT_WR)
            self.assertEqual(
                odebug_re_run.receive_reply(left, 0.5),
                "banner\nresult\n",
            )
        finally:
            left.close()
            right.close()

    def test_complete_response_does_not_wait_for_socket_idle(self):
        fake = mock.Mock()
        fake.recv.side_effect = [b"result\n__ODEBUG_", b"END__\n", AssertionError("read after end marker")]
        self.assertEqual(odebug_re_run.receive_reply(fake, 5), "result\n")
        self.assertEqual(fake.recv.call_count, 2)

    def test_receive_reply_rejects_partial_packet_without_end_marker(self):
        left, right = socket.socketpair()
        try:
            right.sendall(b"banner\nlooks successful but is incomplete")
            right.shutdown(socket.SHUT_WR)
            with self.assertRaisesRegex(ValueError, "without __ODEBUG_END__"):
                odebug_re_run.receive_reply(left, 0.5)
        finally:
            left.close()
            right.close()

    def test_empty_command_reply_is_an_error_not_banner_success(self):
        class FakeSocket:
            def __init__(self):
                self.replies = iter([b"welcome\n", b""])
                self.sent = b""

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

            def settimeout(self, _):
                pass

            def recv(self, _):
                return next(self.replies)

            def sendall(self, value):
                self.sent = value

        fake = FakeSocket()
        with mock.patch.object(
            odebug_re_run.socket, "create_connection", return_value=fake
        ):
            with self.assertRaisesRegex(ValueError, "returned no reply"):
                odebug_re_run.send_command(
                    "host", 4321, "token", "!re module", 1, 0.1
                )
        self.assertEqual(fake.sent, b"AUTH token !re module\n")

    def test_evidence_chunk_identity_offset_and_length_must_match(self):
        payload = {
            "path": "/tmp/current.json",
            "offset": 0,
            "length": 3,
            "size": 3,
            "encoding": "base64",
            "data": base64.b64encode(b"abc").decode(),
        }
        self.assertEqual(
            validate_evidence_chunk(payload, "/tmp/current.json", 0, 3),
            b"abc",
        )
        stale = dict(payload, offset=1)
        with self.assertRaisesRegex(ValueError, "different offset"):
            validate_evidence_chunk(stale, "/tmp/current.json", 0, 3)
        wrong_path = dict(payload, path="/tmp/old.json")
        with self.assertRaisesRegex(ValueError, "different file path"):
            validate_evidence_chunk(wrong_path, "/tmp/current.json", 0, 3)

    def test_evidence_document_rejects_truncated_root(self):
        with self.assertRaisesRegex(ValueError, "truncated"):
            validate_evidence_document({"truncated": True, "records": []})
        self.assertEqual(
            validate_evidence_document({"truncated": False, "records": []}),
            {"truncated": False, "records": []},
        )

    def test_evidence_document_rejects_truncated_record(self):
        with self.assertRaisesRegex(ValueError, r"record 0.*truncated"):
            validate_evidence_document(
                {"truncated": False, "records": [{"command": "!re vc", "truncated": True}]}
            )

    def test_evidence_document_requires_records_array(self):
        with self.assertRaisesRegex(ValueError, "records array"):
            validate_evidence_document({"truncated": False})

    def test_evidence_document_rejects_non_object_records(self):
        for record in (None, "record", 1, []):
            with self.subTest(record=record):
                with self.assertRaisesRegex(ValueError, r"record 0.*object"):
                    validate_evidence_document({"records": [record]})

    def test_evidence_document_requires_boolean_truncated_flags(self):
        for flag in (None, 0, 1, "false", []):
            with self.subTest(flag=flag):
                with self.assertRaisesRegex(ValueError, "truncated flag.*boolean"):
                    validate_evidence_document({"truncated": flag, "records": []})
                with self.assertRaisesRegex(ValueError, "truncated flag.*boolean"):
                    validate_evidence_document({"records": [{"truncated": flag}]})

    def test_evidence_document_allows_missing_truncated_flags(self):
        value = {"records": [{}]}
        self.assertIs(validate_evidence_document(value), value)

    def test_dry_run_builds_scenario_plan(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            scenario = {
                "name": "notification-card",
                "inputs": {
                    "title": "Message",
                    "message": "Body",
                },
                "steps": [
                    "!re module TrollOpen",
                    {"command": "!re vc top", "delay_ms": 10},
                    "!re trace clear",
                ],
            }
            scenario_path = root / "scenario.json"
            scenario_path.write_text(json.dumps(scenario), encoding="utf-8")
            out_dir = root / "out"
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(scenario_path),
                    "--out-dir",
                    str(out_dir),
                    "--dry-run",
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            transcript = json.loads((out_dir / "transcript.json").read_text())
            commands = [step["command"] for step in transcript["steps"]]
            self.assertEqual(commands[0], "!re evidence begin notification-card")
            self.assertIn("!re evidence input message=Body", commands)
            self.assertIn("!re vc top", commands)
            self.assertEqual(commands[-1], "!re evidence end")


if __name__ == "__main__":
    unittest.main()

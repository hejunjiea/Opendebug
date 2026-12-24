#!/usr/bin/env python3

import json
import socket
import sys
import threading
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import odebug_three_library_verify as verify


def module_reply(pid, image_count, rows=(), no_match=False):
    lines = ["[re.module]", f"pid={pid} 镜像数={image_count}"]
    lines.extend(
        f"  {index:3d} {address} {path}"
        for index, address, path in rows
    )
    if no_match:
        lines.append("（没有匹配 “needle” 的镜像）")
    return "\n".join(lines) + "\n"


class ParserTests(unittest.TestCase):
    def test_parse_host_spec_and_reject_invalid_shapes(self):
        spec = verify.parse_host_spec(
            "SpringBoard,61635,TrollOpenJB.dylib,TrollOpenJBReplica.dylib"
        )
        self.assertEqual(spec.name, "SpringBoard")
        self.assertEqual(spec.pid, 61635)
        self.assertEqual(spec.original_module, "TrollOpenJB.dylib")
        self.assertEqual(spec.replica_module, "TrollOpenJBReplica.dylib")

        for value in (
            "SpringBoard,61635,OnlyThree",
            "SpringBoard,0,A,B",
            "SpringBoard,abc,A,B",
            "SpringBoard,1,A,A",
            ",1,A,B",
            "SpringBoard,1,A,B extra",
        ):
            with self.subTest(value=value):
                with self.assertRaises(verify.VerifyError):
                    verify.parse_host_spec(value)

    def test_safe_status_requires_one_explicit_state(self):
        active = verify.parse_safe_status(
            "banner\njbroot: /var/jb\n  当前: 存在 ⇒ 安全模式\n"
        )
        self.assertTrue(active.safe_mode)
        self.assertEqual(active.marker_state, "存在")
        self.assertEqual(active.jbroot, "/var/jb")

        inactive = verify.parse_safe_status(
            "  当前: 不存在 ⇒ 正常注入\n"
        )
        self.assertFalse(inactive.safe_mode)

        with self.assertRaisesRegex(verify.VerifyError, "exactly one"):
            verify.parse_safe_status("banner only\n")
        with self.assertRaisesRegex(verify.VerifyError, "exactly one"):
            verify.parse_safe_status(
                "当前: 存在 ⇒ one\n当前: 不存在 ⇒ two\n"
            )

    def test_module_snapshot_strict_pid_count_index_and_path(self):
        text = module_reply(
            123,
            20,
            [
                (2, "0x100002000", "/var/jb/TrollOpenJBReplica.dylib"),
                (9, "0x100009000", "/var/jb/NestedTrollOpenJBReplica.dylib"),
            ],
        )
        snapshot = verify.parse_module_response(text, 123, "TrollOpenJBReplica")
        self.assertEqual(snapshot.pid, 123)
        self.assertEqual(snapshot.image_count, 20)
        self.assertEqual(len(snapshot.matches), 2)
        self.assertEqual(snapshot.matches[0]["index"], 2)

        invalid_cases = [
            (module_reply(124, 20, [(1, "0x1", "TrollOpenJBReplica")]), "did not match"),
            (module_reply(123, 0), "positive"),
            (module_reply(123, 2, [(2, "0x1", "TrollOpenJBReplica")]), "exceeds"),
            (module_reply(123, 2, [(1, "0x1", "Other")]), "does not contain"),
            (module_reply(123, 2), "no-match"),
            (
                module_reply(
                    123,
                    2,
                    [(1, "0x1", "TrollOpenJBReplica")],
                    no_match=True,
                ),
                "both matches",
            ),
            ("pid=123 镜像数=2\n", "exactly one"),
        ]
        for text_value, error in invalid_cases:
            with self.subTest(error=error):
                with self.assertRaisesRegex(verify.VerifyError, error):
                    verify.parse_module_response(
                        text_value, 123, "TrollOpenJBReplica"
                    )

    def test_empty_match_requires_explicit_no_match_line(self):
        snapshot = verify.parse_module_response(
            module_reply(123, 100, no_match=True),
            123,
            "TrollOpenCameraReplica",
        )
        self.assertEqual(snapshot.image_count, 100)
        self.assertEqual(snapshot.matches, ())

    def test_six_hundred_filtered_rows_can_be_truncated(self):
        rows = [
            (index, f"0x{index + 1:x}", f"/var/jb/Replica-{index}")
            for index in range(600)
        ]
        with self.assertRaisesRegex(verify.VerifyError, "600-row"):
            verify.parse_module_response(
                module_reply(9, 700, rows),
                9,
                "Replica",
            )

    def test_classification(self):
        self.assertEqual(
            verify.classify_module_counts(1, 0), "original-only"
        )
        self.assertEqual(
            verify.classify_module_counts(0, 1), "replica-only"
        )
        self.assertEqual(verify.classify_module_counts(1, 1), "mixed")
        self.assertEqual(verify.classify_module_counts(0, 0), "missing")


class SocketTests(unittest.TestCase):
    def test_query_requires_and_strips_end_marker(self):
        left, right = socket.socketpair()
        captured = []

        def peer():
            captured.append(right.recv(65536))
            right.sendall(
                b"banner\nresult\n__ODEBUG_END__\nstale"
            )
            right.close()

        thread = threading.Thread(target=peer)
        thread.start()
        try:
            with mock.patch.object(
                verify.socket,
                "create_connection",
                return_value=left,
            ):
                result = verify.query_command(
                    "127.0.0.1",
                    "test-token",
                    "!safe status",
                    1.0,
                )
        finally:
            thread.join(timeout=2)
            left.close()
        self.assertEqual(result, "banner\nresult\n")
        self.assertEqual(
            captured[0], b"AUTH test-token !safe status\n"
        )

    def test_eof_without_end_marker_fails_closed(self):
        left, right = socket.socketpair()

        def peer():
            right.recv(65536)
            right.sendall(b"partial response")
            right.close()

        thread = threading.Thread(target=peer)
        thread.start()
        try:
            with mock.patch.object(
                verify.socket,
                "create_connection",
                return_value=left,
            ):
                with self.assertRaisesRegex(
                    verify.VerifyError, "before the __ODEBUG_END__"
                ):
                    verify.query_command(
                        "127.0.0.1",
                        "token",
                        "!safe status",
                        1.0,
                    )
        finally:
            thread.join(timeout=2)
            left.close()

    def test_timeout_without_end_marker_fails_closed(self):
        left, right = socket.socketpair()

        def peer():
            right.recv(65536)

        thread = threading.Thread(target=peer)
        thread.start()
        try:
            with mock.patch.object(
                verify.socket,
                "create_connection",
                return_value=left,
            ):
                with self.assertRaisesRegex(
                    verify.VerifyError, "timed out before"
                ):
                    verify.query_command(
                        "127.0.0.1",
                        "token",
                        "!safe status",
                        0.05,
                    )
        finally:
            right.close()
            thread.join(timeout=2)
            left.close()


class ReportTests(unittest.TestCase):
    def test_original_only_helper_must_share_a_paired_pid(self):
        with self.assertRaisesRegex(verify.VerifyError, "paired PID"):
            verify.run_verification(
                "host", "token", [verify.HostSpec("main", 10, "A", "B")], 1.0,
                query=lambda *_args: self.fail("invalid spec reached the daemon"),
                original_only_specs=[verify.HostSpec("helper", 11, "C", "D")],
            )

    def test_original_only_helper_follows_paired_mode(self):
        main_spec = verify.HostSpec("SpringBoard", 10, "Main.dylib", "Replica.dylib")
        helper_spec = verify.HostSpec(
            "SpringBoard-helper", 10, "Helper.dylib", "OldHelperReplica.dylib"
        )
        cases = (
            ("original", ["Helper.dylib"], [], True),
            ("replica", [], [], True),
            ("original", [], [], False),
            ("original", ["Helper.dylib", "Helper.dylib"], [], False),
            ("original", ["OtherHelper.dylib"], [], False),
            ("replica", ["Helper.dylib"], [], False),
            ("replica", [], ["OldHelperReplica.dylib"], False),
        )
        for mode, original_helpers, legacy_helpers, passes in cases:
            with self.subTest(mode=mode, original=original_helpers, legacy=legacy_helpers):
                modules = {
                    "Main.dylib": ["Main.dylib"] if mode == "original" else [],
                    "Replica.dylib": ["Replica.dylib"] if mode == "replica" else [],
                    "Helper.dylib": original_helpers,
                    "OldHelperReplica.dylib": legacy_helpers,
                }

                def query(_host, _token, command, _timeout):
                    if command == "!safe status":
                        return "当前: 不存在 ⇒ 正常注入\n"
                    matches = modules[command.split()[-1]]
                    rows = [
                        (index, f"0x{index + 1:x}", f"/var/jb/{name}")
                        for index, name in enumerate(matches)
                    ]
                    return module_reply(10, 10, rows, no_match=not rows)

                report = verify.run_verification(
                    "host", "token", [main_spec], 1.0,
                    query=query, original_only_specs=[helper_spec],
                )
                self.assertEqual(report["status"], "pass" if passes else "fail")
                self.assertEqual(report["mode"], mode)
                helper = report["original_only_targets"][0]
                self.assertEqual(helper["original"]["result"]["count"], len(original_helpers))
                self.assertEqual(helper["replica"]["result"]["count"], len(legacy_helpers))
                self.assertEqual(bool(helper["errors"]), not passes)

    def test_run_rejects_invalid_direct_spec(self):
        with self.assertRaisesRegex(verify.VerifyError, "positive pid"):
            verify.run_verification(
                "host",
                "token",
                [verify.HostSpec("bad", 0, "Original", "Replica")],
                1.0,
                query=lambda *_args: "",
            )

    def test_replica_only_report_passes_and_uses_stable_json(self):
        replies = {
            "!safe status": "jbroot: /var/jb\n  当前: 不存在 ⇒ 正常注入\n",
            "!re module 100 TrollOpenJB.dylib": module_reply(
                100, 50, no_match=True
            ),
            "!re module 100 TrollOpenJBReplica.dylib": module_reply(
                100, 50, [(7, "0x100007000", "/var/jb/TrollOpenJBReplica.dylib")]
            ),
        }
        calls = []

        def query(host, token, command, timeout):
            calls.append((host, token, command, timeout))
            return replies[command]

        report = verify.run_verification(
            "172.20.10.1",
            "secret",
            [
                verify.parse_host_spec(
                    "SpringBoard,100,TrollOpenJB.dylib,"
                    "TrollOpenJBReplica.dylib"
                )
            ],
            1.5,
            query=query,
        )
        self.assertEqual(report["status"], "pass")
        self.assertEqual(report["mode"], "replica")
        self.assertEqual(report["targets"][0]["classification"], "replica-only")
        self.assertEqual(
            calls[0][2], "!safe status"
        )
        rendered = verify.render_json(report)
        self.assertEqual(rendered, verify.render_json(report))
        decoded = json.loads(rendered)
        self.assertEqual(decoded["schema"], verify.SCHEMA)
        self.assertNotIn("secret", rendered)

    def test_mixed_inconsistent_or_changed_counts_fail_closed(self):
        safe = "当前: 不存在 ⇒ 正常注入\n"

        def mixed_query(host, token, command, timeout):
            if command == "!safe status":
                return safe
            if command.endswith("Original"):
                return module_reply(
                    10, 10, [(1, "0x1", "/var/jb/Original")]
                )
            return module_reply(
                10, 10, [(2, "0x2", "/var/jb/Replica")]
            )

        mixed = verify.run_verification(
            "host",
            "token",
            [verify.HostSpec("one", 10, "Original", "Replica")],
            1.0,
            query=mixed_query,
        )
        self.assertEqual(mixed["status"], "fail")
        self.assertEqual(mixed["targets"][0]["classification"], "mixed")

        def changed_query(host, token, command, timeout):
            if command == "!safe status":
                return safe
            if command.endswith("Original"):
                return module_reply(10, 10, no_match=True)
            return module_reply(10, 11, [(1, "0x1", "/var/jb/Replica")])

        changed = verify.run_verification(
            "host",
            "token",
            [verify.HostSpec("one", 10, "Original", "Replica")],
            1.0,
            query=changed_query,
        )
        self.assertEqual(changed["status"], "fail")
        self.assertEqual(changed["targets"][0]["classification"], "error")

        def inconsistent_query(host, token, command, timeout):
            if command == "!safe status":
                return safe
            pid = int(command.split()[2])
            if pid == 10 and command.endswith("Original"):
                return module_reply(
                    pid,
                    10,
                    [(1, "0x1", "/var/jb/Original")],
                )
            if pid == 10:
                return module_reply(pid, 10, no_match=True)
            if command.endswith("Original"):
                return module_reply(pid, 10, no_match=True)
            return module_reply(
                pid,
                10,
                [(2, "0x2", "/var/jb/Replica")],
            )

        inconsistent = verify.run_verification(
            "host",
            "token",
            [
                verify.HostSpec("one", 10, "Original", "Replica"),
                verify.HostSpec("two", 20, "Original", "Replica"),
            ],
            1.0,
            query=inconsistent_query,
        )
        self.assertEqual(inconsistent["status"], "fail")
        self.assertIsNone(inconsistent["mode"])

    def test_active_safe_mode_fails_even_when_modules_are_pure(self):
        def query(host, token, command, timeout):
            if command == "!safe status":
                return "当前: 存在 ⇒ 安全模式\n"
            if command.endswith("Original"):
                return module_reply(
                    7, 3, [(0, "0x1", "/var/jb/Original")]
                )
            return module_reply(7, 3, no_match=True)

        report = verify.run_verification(
            "host",
            "token",
            [verify.HostSpec("one", 7, "Original", "Replica")],
            1.0,
            query=query,
        )
        self.assertEqual(report["status"], "fail")
        self.assertTrue(report["safe"]["safe_mode"])


if __name__ == "__main__":
    unittest.main()

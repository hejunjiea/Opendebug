import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import odebug_trace_probe as probe  # noqa: E402


class TraceProbeTests(unittest.TestCase):
    def test_return_event_does_not_double_legacy_call_count(self):
        entry = "[TANHook] seq=1 -[TOJBClass012 TOJBMETHOD231] main=1 receiver=0x123"
        returned = "[TANHookReturn] seq=2 -[TOJBClass012 TOJBMETHOD231] main=1 receiver=0x123"
        self.assertEqual(
            probe.trace_lines(entry + "\n" + returned, "TOJBClass012", "TOJBMETHOD231"),
            [entry],
        )

    def run_probe(self, replies, directory, *extra):
        token = Path(directory) / "token"
        token.write_text("test-token\n", encoding="utf-8")
        out = Path(directory) / "out"
        argv = [
            "odebug_trace_probe.py",
            "--host", "device.invalid",
            "--token-file", str(token),
            "--class-name", "TOJBClass004",
            "--selector", "TOJBMETHOD214:",
            "--observe-seconds", "1",
            "--ttl", "4",
            "--out-dir", str(out),
            *extra,
        ]
        with mock.patch.object(sys, "argv", argv), \
             mock.patch.object(probe, "send_command", side_effect=replies), \
             mock.patch.object(probe.time, "sleep", return_value=None):
            code = probe.main()
        return code, json.loads((out / "transcript.json").read_text())

    def test_success_requires_trace_and_cleanup(self):
        replies = [
            "(无活跃 hook)",
            "found=yes typeEncoding=v@:@",
            "OK: 已 hook TOJBClass004.TOJBMETHOD214:（4 秒后自动恢复）",
            "TOJBClass004|TOJBMETHOD214: (v@:@) ttl=4s expiresAt=1",
            "[TANHook] seq=1 -[TOJBClass004 TOJBMETHOD214:] => 0x0",
            "TOJBClass004|TOJBMETHOD214: (v@:@) ttl=3s expiresAt=1",
            "OK: 已恢复 TOJBClass004.TOJBMETHOD214:",
            "OK: 已恢复 0 个 hook",
            "(无活跃 hook)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 0)
        self.assertEqual(result["status"], "COLLECTED")
        self.assertEqual(result["callCount"], 1)
        self.assertTrue(all(result["cleanup"].values()))

    def test_existing_hook_blocks_before_selector_or_add(self):
        replies = [
            "TOJBClass004|TOJBMETHOD214: (v@:@) ttl=10s expiresAt=1",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertIn("existing active hooks", result["error"])

    def test_no_calls_is_not_reported_as_collected(self):
        replies = [
            "(无活跃 hook)",
            "found=yes typeEncoding=v@:@",
            "OK: 已 hook TOJBClass004.TOJBMETHOD214:",
            "TOJBClass004|TOJBMETHOD214: (v@:@)",
            "(no matching [TANHook] lines)",
            "TOJBClass004|TOJBMETHOD214: (v@:@)",
            "OK: 已恢复 TOJBClass004.TOJBMETHOD214:",
            "OK: 已恢复 0 个 hook",
            "(无活跃 hook)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 0)
        self.assertEqual(result["status"], "NO_CALLS")
        self.assertEqual(result["callCount"], 0)

    def test_target_validation_rejects_whitespace(self):
        with self.assertRaises(ValueError):
            probe.validate_target("TOJBClass004", "TOJBMETHOD214: --ttl 99")

    def test_cleanup_failure_blocks_even_with_calls(self):
        replies = [
            "(无活跃 hook)",
            "found=yes typeEncoding=v@:@",
            "OK: 已 hook TOJBClass004.TOJBMETHOD214:",
            "TOJBClass004|TOJBMETHOD214: (v@:@)",
            "[TANHook] seq=1 -[TOJBClass004 TOJBMETHOD214:] => 0x0",
            "TOJBClass004|TOJBMETHOD214: (v@:@)",
            "FAIL: 未 hook",
            "FAIL: 清理失败",
            "TOJBClass004|TOJBMETHOD214: (v@:@)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertIn("cleanup", result["error"])
        self.assertFalse(result["cleanup"]["finalListEmpty"])


if __name__ == "__main__":
    unittest.main()

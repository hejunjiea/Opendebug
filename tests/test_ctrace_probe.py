import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import odebug_ctrace_probe as probe  # noqa: E402


class CTraceProbeTests(unittest.TestCase):
    def run_probe(self, replies, directory):
        token = Path(directory) / "token"
        token.write_text("test-token\n", encoding="utf-8")
        out = Path(directory) / "out"
        argv = [
            "odebug_ctrace_probe.py",
            "--host", "device.invalid",
            "--token-file", str(token),
            "--module", "TrollOpenJB.dylib",
            "--arch", "arm64e",
            "--uuid", "2792C192-3023-3FE1-B18F-277EB960B1B6",
            "--sha256", "09e88fcf4797a5577c1da050d789ea547abf0dd510655174692bde48108326c5",
            "--offset", "0x432F4",
            "--offset", "0x43490",
            "--observe-seconds", "1",
            "--out-dir", str(out),
        ]
        with mock.patch.object(sys, "argv", argv), \
             mock.patch.object(probe, "send_command", side_effect=replies), \
             mock.patch.object(probe.time, "sleep", return_value=None):
            code = probe.main()
        return code, json.loads((out / "transcript.json").read_text())

    def success_replies(self):
        return [
            "(无活跃 C trace)",
            "OK: C trace group=7 probes=2 ttl=40s module=TrollOpenJB.dylib arch=arm64e",
            "group=7 slot=0 module=/var/jb/usr/lib/TweakInject/TrollOpenJB.dylib arch=arm64e offset=0x432f4 target=0x123 calls=1 ttl=39s",
            "group=7 slot=0 module=/var/jb/usr/lib/TweakInject/TrollOpenJB.dylib arch=arm64e offset=0x432f4 target=0x123 calls=1 ttl=30s",
            "[TANCtrace] seq=1 event=enter slot=0 group=7 target=0x123 offset=0x432f4",
            "OK: 已恢复 C trace group=7",
            "OK: 已恢复 2 个 C trace",
            "(无活跃 C trace)",
        ]

    def test_success_collects_and_cleans(self):
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(self.success_replies(), directory)
        self.assertEqual(code, 0)
        self.assertEqual(result["status"], "COLLECTED")
        self.assertEqual(result["group"], 7)
        self.assertEqual(result["callCount"], 1)
        self.assertTrue(result["cleanup"]["clear"])
        self.assertTrue(result["cleanup"]["finalListEmpty"])

    def test_uuid_or_hash_mismatch_blocks_without_install(self):
        replies = [
            "(无活跃 C trace)",
            "FAIL: UUID 不匹配: expected=x actual=y",
            "OK: 已恢复 0 个 C trace",
            "(无活跃 C trace)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertIn("UUID", result["error"])
        self.assertFalse(result["cleanup"]["clear"] is False)

    def test_existing_group_blocks_before_add(self):
        replies = [
            "group=3 slot=0 module=old arch=arm64e offset=0x1 target=0x2 calls=0 ttl=4s",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertIn("existing C trace probes", result["error"])

    def test_partial_install_blocked_still_attempts_cleanup(self):
        replies = [
            "(无活跃 C trace)",
            "BLOCKED: MSHookFunction 失败 offset=0x43490；部分安装回滚失败，activeGroup=9 ttl=40s",
            "OK: 已恢复 C trace group=9",
            "OK: 已恢复 1 个 C trace",
            "(无活跃 C trace)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertEqual(result["group"], 9)
        self.assertTrue(result["cleanup"]["clear"])
        self.assertTrue(result["cleanup"]["finalListEmpty"])

    def test_no_calls_requires_cleanup(self):
        replies = [
            "(无活跃 C trace)",
            "OK: C trace group=4 probes=2 ttl=40s module=TrollOpenJB.dylib arch=arm64e",
            "group=4 slot=0 module=m arch=arm64e offset=0x1 target=0x2 calls=0 ttl=38s",
            "group=4 slot=0 module=m arch=arm64e offset=0x1 target=0x2 calls=0 ttl=30s",
            "(no matching [TANCtrace] lines)",
            "OK: 已恢复 C trace group=4",
            "OK: 已恢复 2 个 C trace",
            "(无活跃 C trace)",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 0)
        self.assertEqual(result["status"], "NO_CALLS")
        self.assertEqual(result["callCount"], 0)

    def test_cleanup_failure_is_blocked(self):
        replies = [
            "(无活跃 C trace)",
            "OK: C trace group=5 probes=1 ttl=40s module=m arch=arm64e",
            "group=5 slot=0 module=m arch=arm64e offset=0x1 target=0x2 calls=0 ttl=38s",
            "group=5 slot=0 module=m arch=arm64e offset=0x1 target=0x2 calls=0 ttl=30s",
            "(no matching [TANCtrace] lines)",
            "FAIL: 恢复失败",
            "FAIL: 清理失败",
            "group=5 slot=0 module=m arch=arm64e offset=0x1 target=0x2 calls=0 ttl=20s",
        ]
        with tempfile.TemporaryDirectory() as directory:
            code, result = self.run_probe(replies, directory)
        self.assertEqual(code, 1)
        self.assertEqual(result["status"], "BLOCKED")
        self.assertIn("cleanup", result["error"])
        self.assertFalse(result["cleanup"]["finalListEmpty"])



class CTraceTimingTests(unittest.TestCase):
    def line(self, event, seq, tick, tid=1, slot=0, numer=125, denom=3):
        return (f"[TANCtrace] seq={seq} event={event} slot={slot} group=1 offset=0x1234 "
                f"tick={tick} tid={tid} timebase_numer={numer} timebase_denom={denom}")

    def test_integer_ticks_and_interleaved_threads(self):
        big = 2**60
        lines = [self.line("enter", 1, big), self.line("enter", 2, 7, tid=2),
                 self.line("leave", 3, 31, tid=2), self.line("leave", 4, big + 72)]
        v = probe.summarize_call_timings(lines)
        r = next(iter(v["functions"].values()))
        self.assertEqual(r["calls"], 2)
        self.assertAlmostEqual(r["totalMs"], .004)
        self.assertAlmostEqual(r["maxMs"], .003)
        self.assertEqual(v["orphanLeaves"], 0)

    def test_legacy_and_truncated_logs_do_not_invent_durations(self):
        v = probe.summarize_call_timings(["[TANCtrace] seq=0 event=enter slot=0 group=1",
                                         self.line("leave", 2, 5, tid=2),
                                         self.line("enter", 3, 100)])
        self.assertFalse(v["available"])
        self.assertEqual((v["legacyLines"], v["orphanLeaves"], v["unclosedEnters"]), (1, 1, 1))

    def test_invalid_timebase_and_negative_duration(self):
        v = probe.summarize_call_timings([self.line("enter", 1, 100),
                                         self.line("leave", 2, 99),
                                         self.line("leave", 3, 101, denom=0)])
        self.assertFalse(v["available"])
        self.assertEqual((v["invalidPairs"], v["invalidLines"]), (1, 1))

    def test_mismatched_timebase_and_duplicate_input(self):
        start = self.line("enter", 1, 0)
        v = probe.summarize_call_timings([start, start, self.line("leave", 2, 24, numer=1)])
        self.assertFalse(v["available"])
        self.assertEqual((v["duplicateLines"], v["invalidPairs"]), (1, 1))

    def test_native_record_contract(self):
        source = (ROOT / "src" / "plugin" / "TANFunctionTrace.m").read_text()
        self.assertEqual(source.count("tick=%llu tid=%llu timebase_numer=%u timebase_denom=%u"), 2)
        self.assertEqual(source.count("uint64_t traceTick = mach_absolute_time();"), 2)
        self.assertIn("mach_timebase_info(&traceBase);", source)

if __name__ == "__main__":
    unittest.main()

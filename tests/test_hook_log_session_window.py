from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "plugin" / "TANHookConsole.m"


class HookLogSessionWindowTests(unittest.TestCase):
    def setUp(self):
        self.source = SOURCE.read_text(encoding="utf-8")

    def function_body(self, name):
        start = self.source.rindex(name)
        end = self.source.index("\n}\n", start) + 3
        return self.source[start:end]

    def test_first_hook_records_a_log_offset(self):
        body = self.function_body("static BOOL tan_hookMethodWithExpiry")
        self.assertIn("tan_hookActiveCount() == 0", body)
        self.assertIn("tan_hookMarkLogSessionStart()", body)
        self.assertLess(
            body.index("tan_hookMarkLogSessionStart()"),
            body.index("MSHookMessageEx"),
        )

    def test_duplicate_and_full_slot_checks_precede_swizzle(self):
        body = self.function_body("static BOOL tan_hookMethodWithExpiry")
        swizzle = body.index("MSHookMessageEx")
        self.assertLess(body.index("tan_hookSlotIndex(cls, sel)"), swizzle)
        self.assertLess(body.index("tan_hookFreeSlot()"), swizzle)
        self.assertIn("method_setImplementation(m, rawImp)", body)

    def test_trace_log_reads_only_after_session_offset(self):
        body = self.function_body("static NSString *tan_hookLogRead")
        self.assertIn("tan_hookLogSessionOffset", body)
        self.assertIn("seekToEndOfFile", body)
        self.assertIn("seekToFileOffset:start", body)
        self.assertIn("readDataToEndOfFile", body)
        self.assertIn("sessionOffset=", body)


if __name__ == "__main__":
    unittest.main()

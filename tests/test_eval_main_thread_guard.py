import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from console_source import console_source


class EvalMainThreadGuardTests(unittest.TestCase):
    def test_eval_rejects_background_uikit_before_invocation(self):
        source = console_source(ROOT)

        self.assertIn(
            "TANDebugConsoleEvalExpressionRequiresMainThread",
            source,
        )
        self.assertIn('objc_getClass("UIView")', source)
        self.assertIn('objc_getClass("CALayer")', source)
        self.assertIn('objc_getClass("NSUserDefaults")', source)
        self.assertIn('@"alloc", @"allocWithZone:", @"new", @"init"', source)
        self.assertIn('@"persistentDomainForName:"', source)
        self.assertGreaterEqual(
            source.count(
                "TANDebugConsoleEvalExpressionRequiresMainThread(expr)"
            ),
            1,
        )
        self.assertGreaterEqual(
            source.count(
                "TANDebugConsoleEvalExpressionRequiresMainThread(raw)"
            ),
            1,
        )
        self.assertIn("拒绝在后台执行 UIKit/CoreAnimation", source)
        self.assertIn("!re ui / !re ivars / !re snapshot", source)

    def test_preferences_reads_are_blocked_before_eval(self):
        source = console_source(ROOT)
        marker = source.index(
            "TANDebugConsoleEvalExpressionRequiresMainThread(NSString"
        )
        guard = source[marker:source.index("/// 递归求值", marker)]
        self.assertIn('objc_getClass("NSUserDefaults")', guard)
        self.assertIn('@"persistentDomainForName:"', guard)
        self.assertIn('@"CFPreferencesCopyAppValue"', guard)


if __name__ == "__main__":
    unittest.main()

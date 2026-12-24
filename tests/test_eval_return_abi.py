import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "TANDebugConsole.m"


class EvalReturnABITests(unittest.TestCase):
    def test_eval_uses_return_type_aware_dispatch(self):
        source = SOURCE.read_text(encoding="utf-8")

        self.assertIn("static id tan_invokeResult", source)
        self.assertIn("method_getReturnType", source)
        self.assertIn("return tan_invokeResult(target, s, NO, nil, 0);", source)
        self.assertNotIn(
            "return ((id(*)(id,SEL))objc_msgSend)(target, s);",
            source,
        )


if __name__ == "__main__":
    unittest.main()

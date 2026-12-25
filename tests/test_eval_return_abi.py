import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(Path(__file__).resolve().parent / "support"))
from console_source import console_source


class EvalReturnABITests(unittest.TestCase):
    def test_eval_uses_return_type_aware_dispatch(self):
        source = console_source(ROOT)

        self.assertIn("static id tan_invokeResult", source)
        self.assertIn("method_getReturnType", source)
        self.assertIn("return tan_invokeResult(target, s, NO, nil, 0);", source)
        self.assertNotIn(
            "return ((id(*)(id,SEL))objc_msgSend)(target, s);",
            source,
        )


if __name__ == "__main__":
    unittest.main()

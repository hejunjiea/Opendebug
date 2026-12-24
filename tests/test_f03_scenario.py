import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from odebug_re_run import build_plan


class F03ScenarioTests(unittest.TestCase):
    def test_f03_only_registers_three_requested_traces_with_20s_ttl(self):
        scenario = json.loads((ROOT / "tools/scenarios/F03-gesture-hit-test.json").read_text())
        commands = [step["command"] for step in build_plan(scenario)]
        self.assertEqual(commands[0], "!re evidence begin F03-gesture-hit-test")
        self.assertEqual(commands[1:-1], [
            "!re trace add TOJBClass041 gestureRecognizer:shouldReceiveTouch: --ttl 20",
            "!re trace add TOJBClass041 gestureRecognizerShouldBegin: --ttl 20",
            "!re trace add TOJBClass041 TOJBMETHOD182: --ttl 20",
        ])
        self.assertEqual(commands[-1], "!re evidence end")


if __name__ == "__main__":
    unittest.main()

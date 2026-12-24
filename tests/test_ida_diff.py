#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_ida_diff.py"


def evidence(selector: str, callees=None):
    return {
        "methods": [
            {
                "class": "Demo",
                "selector": selector,
                "callees": callees or [],
                "idaOffset": "0x100",
            }
        ]
    }


class IdaDiffTests(unittest.TestCase):
    def test_diff(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "original.json"
            replica = root / "replica.json"
            out = root / "diff.json"
            original.write_text(json.dumps(evidence("a:", ["callee"])))
            replica.write_text(json.dumps(evidence("a:", [])))
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--original", str(original),
                    "--replica", str(replica),
                    "--out", str(out),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1)
            report = json.loads(out.read_text())
            self.assertEqual(report["counts"]["missingMethods"], 0)
            self.assertEqual(report["counts"]["missingCallEdges"], 1)


if __name__ == "__main__":
    unittest.main()

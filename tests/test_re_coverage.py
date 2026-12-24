#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_re_coverage.py"


def evidence(selector: str, owner: str = "DemoView"):
    return {
        "format": "odebug-re-evidence-v1",
        "name": "coverage",
        "inputs": {},
        "records": [
            {
                "command": "!re selector 0x1234 selector",
                "output": f"owner={owner}\nselector={selector}\n",
                "truncated": False,
            }
        ],
    }


class CoverageTests(unittest.TestCase):
    def test_hook_registration_is_not_observation_but_hook_log_is(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            registration = {
                "records": [
                    {"command": "!hook DemoView setValue:", "output": "hook installed\n"},
                    {"command": "!re trace add DemoView setValue:", "output": "registered\n"},
                ]
            }
            observed = {
                "records": [{"command": "!hook log", "output": "[TANHook] -[DemoView setValue:] arg=1\n"}]
            }
            (root / "original.json").write_text(json.dumps(registration))
            (root / "replica.json").write_text(json.dumps(observed))
            result = subprocess.run(
                [sys.executable, str(TOOL), "--original", str(root / "original.json"),
                 "--replica", str(root / "replica.json")], capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            item = json.loads(result.stdout)["selectors"][0]
            self.assertFalse(item["originalObserved"])
            self.assertTrue(item["replicaObserved"])

    def test_unsuccessful_lookup_is_not_verified(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            capture = evidence("missing:")
            record = capture["records"][0]
            record.update(command="!re selector DemoView missing:",
                          output="selector=missing:\nfound=no\n")
            for name in ("original", "replica"):
                (root / name).write_text(json.dumps(capture))
            result = subprocess.run(
                [sys.executable, str(TOOL), "--original", str(root / "original"),
                 "--replica", str(root / "replica")], capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)["selectors"], [])

    def test_missing_and_verified_selectors(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "original.json").write_text(json.dumps(evidence("a:")))
            (root / "replica.json").write_text(json.dumps(evidence("a:")))
            (root / "implemented.json").write_text(
                json.dumps([{"class": "DemoView", "selector": "a:"}])
            )
            (root / "ida.json").write_text(
                json.dumps([
                    {"class": "DemoView", "selector": "a:", "address": "0x100"},
                    {"class": "DemoView", "selector": "b:", "address": "0x200"},
                ])
            )
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--original", str(root / "original.json"),
                    "--replica", str(root / "replica.json"),
                    "--implemented", str(root / "implemented.json"),
                    "--ida", str(root / "ida.json"),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(result.stdout)
            statuses = {(item["selector"], item["status"]) for item in report["selectors"]}
            self.assertIn(("a:", "verified"), statuses)
            self.assertIn(("b:", "unimplemented"), statuses)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_evidence_patch.py"


class EvidencePatchTests(unittest.TestCase):
    def test_patch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_file = root / "Demo.m"
            source_file.write_text("@implementation Demo\n- (void)run { }\n@end\n")
            ida = root / "ida.json"
            source = root / "source.json"
            patch = root / "evidence.patch"
            report = root / "report.json"
            ida.write_text(
                json.dumps(
                    {
                        "sourceRoot": str(root),
                        "methods": [
                            {
                                "class": "Demo",
                                "selector": "run",
                                "idaOffset": "0x100",
                            },
                            {
                                "class": "Demo",
                                "selector": "setTrivial:",
                                "idaOffset": "0x200",
                                "callees": ["_objc_storeStrong"],
                                "layoutCandidates": [
                                    {"kind": "immediate", "value": "#0x8"}
                                ],
                            },
                        ]
                    }
                )
            )
            source.write_text(
                json.dumps(
                    {
                        "methods": [
                            {
                                "class": "Demo",
                                "selector": "run",
                                "kind": "instance",
                                "file": str(source_file),
                                "line": 2,
                                "evidence": None,
                            },
                            {
                                "class": "Demo",
                                "selector": "setTrivial:",
                                "kind": "instance",
                                "file": str(source_file),
                                "line": 3,
                                "hookMode": "property-synthesized",
                                "evidence": None,
                            },
                        ]
                    }
                )
            )
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--ida", str(ida),
                    "--source", str(source),
                    "--patch", str(patch),
                    "--report", str(report),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            patch_text = patch.read_text()
            self.assertIn("// evidence: ida:0x100", patch_text)
            self.assertIn("--- a/Demo.m", patch_text)
            self.assertIn("+++ b/Demo.m", patch_text)
            self.assertNotIn(str(root), patch_text)
            report_data = json.loads(report.read_text())
            self.assertEqual(report_data["recordCount"], 1)
            check = subprocess.run(
                ["git", "apply", "--check", str(patch)],
                cwd=root,
                capture_output=True,
                text=True,
            )
            self.assertEqual(check.returncode, 0, check.stderr)


if __name__ == "__main__":
    unittest.main()

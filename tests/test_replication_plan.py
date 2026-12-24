#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_replication_plan.py"


class ReplicationPlanTests(unittest.TestCase):
    def test_plan(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            ida = {
                "methods": [
                    {
                        "class": "DemoView",
                        "selector": "layoutSubviews",
                        "idaOffset": "0x100",
                        "layoutCandidates": [{"kind": "immediate", "value": "#0x8"}],
                    },
                    {
                        "class": "DemoView",
                        "selector": "missing:",
                        "idaOffset": "0x200",
                    },
                    {
                        "class": "DemoView",
                        "selector": "setTrivial:",
                        "idaOffset": "0x300",
                        "callees": ["_objc_storeStrong"],
                        "layoutCandidates": [
                            {"kind": "immediate", "value": "#0x8"}
                        ],
                    },
                    {
                        "class": "DemoView",
                        "selector": "unbuilt:",
                        "idaOffset": "0x400",
                    },
                ]
            }
            source = {
                "sourceRoot": str(root),
                "methods": [
                    {
                        "class": "DemoView",
                        "selector": "layoutSubviews",
                        "file": "DemoView.m",
                        "line": 10,
                        "hookMode": "source",
                        "evidence": None,
                    },
                    {
                        "class": "DemoView",
                        "selector": "setTrivial:",
                        "file": "DemoView.h",
                        "line": 20,
                        "hookMode": "property-synthesized",
                        "evidence": None,
                    },
                    {
                        "class": "DemoView",
                        "selector": "unbuilt:",
                        "file": str(root / "Unbuilt.m"),
                        "line": 30,
                        "hookMode": "source",
                        "evidence": "// evidence: ida:0x400",
                    },
                ]
            }
            ida_path = root / "ida.json"
            source_path = root / "source.json"
            out = root / "plan.json"
            markdown = root / "plan.md"
            (root / "DemoView.m").write_text("// built\n", encoding="utf-8")
            (root / "DemoView.h").write_text("// property header\n", encoding="utf-8")
            (root / "Unbuilt.m").write_text("// not integrated\n", encoding="utf-8")
            deps = root / "deps"
            deps.mkdir()
            (deps / "DemoView.m.Td").write_text(
                f"{root / 'DemoView.m.o'}: {root / 'DemoView.m'} "
                f"{root / 'DemoView.h'}\n",
                encoding="utf-8",
            )
            ida_path.write_text(json.dumps(ida), encoding="utf-8")
            source_path.write_text(json.dumps(source), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--ida", str(ida_path),
                    "--source", str(source_path),
                    "--out", str(out),
                    "--markdown", str(markdown),
                    "--built-dependencies-dir", str(deps),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text())
            statuses = {(item["selector"], item["status"]) for item in report["items"]}
            self.assertIn(("layoutSubviews", "needs-evidence"), statuses)
            self.assertIn(("setTrivial:", "implemented"), statuses)
            self.assertIn(("unbuilt:", "source-not-built"), statuses)
            self.assertIn(("missing:", "missing"), statuses)
            self.assertTrue(markdown.exists())


if __name__ == "__main__":
    unittest.main()

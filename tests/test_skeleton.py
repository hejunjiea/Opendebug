#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_skeleton.py"


class SkeletonTests(unittest.TestCase):
    def test_generate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            evidence = root / "ida.json"
            out = root / "generated"
            evidence.write_text(
                json.dumps(
                    {
                        "methods": [
                            {
                                "class": "DemoView",
                                "selector": "layoutSubviews",
                                "kind": "instance",
                                "idaOffset": "0x100",
                                "prototype": "void -[DemoView layoutSubviews](void)",
                            },
                            {
                                "class": "DemoView",
                                "selector": "sizeForItem:mode:",
                                "kind": "instance",
                                "idaOffset": "0x200",
                                "prototype": "",
                            },
                            {
                                "class": "DemoView",
                                "selector": ".cxx_destruct",
                                "kind": "instance",
                                "idaOffset": "0x300",
                                "prototype": "",
                            },
                        ],
                        "hookXrefs": [],
                    }
                ),
                encoding="utf-8",
            )
            result = subprocess.run(
                [sys.executable, str(TOOL), "--ida", str(evidence), "--out", str(out)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            source = (out / "Sources" / "DemoView.m").read_text()
            self.assertIn("evidence: ida:0x100", source)
            self.assertIn("sizeForItem: (id)sizeForItem mode: (id)mode", source)
            self.assertNotIn(".cxx_destruct", source)


if __name__ == "__main__":
    unittest.main()

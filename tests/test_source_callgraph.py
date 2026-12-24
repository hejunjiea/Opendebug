#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_source_callgraph.py"


class SourceCallgraphTests(unittest.TestCase):
    def test_graph(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source_file = root / "Demo.m"
            source_file.write_text(
                """
@implementation Demo
- (void)run {
  [self helper:1 value:2];
  [[Other shared] refresh];
}
@end
"""
            )
            source_json = root / "source.json"
            out = root / "graph.json"
            source_json.write_text(
                json.dumps(
                    {
                        "methods": [
                            {
                                "class": "Demo",
                                "selector": "run",
                                "file": str(source_file),
                                "line": 3,
                            }
                        ]
                    }
                )
            )
            result = subprocess.run(
                [sys.executable, str(TOOL), "--source", str(source_json), "--out", str(out)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            graph = json.loads(out.read_text())
            calls = graph["methods"][0]["calls"]
            self.assertIn("Demo|helper:value:", calls)
            self.assertIn("Other|refresh", calls)


if __name__ == "__main__":
    unittest.main()

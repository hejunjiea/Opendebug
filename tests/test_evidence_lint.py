#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_evidence_lint.py"


class EvidenceLintTests(unittest.TestCase):
    def run_documents(self, ida, source, *flags):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, value in (("ida", ida), ("source", source)):
                (root / (name + ".json")).write_text(json.dumps(value))
            result = subprocess.run(
                [sys.executable, "-B", str(TOOL), "--ida", str(root / "ida.json"),
                 "--source", str(root / "source.json"), "--out", str(root / "out.json"), *flags],
                capture_output=True, text=True)
            return result, json.loads((root / "out.json").read_text())

    def test_invalid_exports_fail_closed(self):
        valid = {"methods": [{"class": "Demo", "selector": "refresh"}]}
        cases = [({}, "missing-methods"), ({"methods": []}, "empty-methods"),
                 ({"selectors": []}, "empty-methods"),
                 ({"methods": None}, "invalid-methods"),
                 ({"methods": {}}, "invalid-methods"),
                 ({"methods": [None, "bad", {}]}, "empty-methods"),
                 ({"selectors": [{"class": None, "selector": "run"},
                                 {"class": "+", "selector": "run"},
                                 {"class": "Demo", "selector": " "}]}, "empty-methods")]
        for side in ("ida", "source"):
            for document, reason in cases:
                for flags in ((), ("--ignore-not-in-ida", "--allow-unannotated-constants")):
                    with self.subTest(side=side, document=document, flags=flags):
                        result, report = self.run_documents(
                            document if side == "ida" else valid,
                            document if side == "source" else valid, *flags)
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn({"kind": "invalid-export", "input": side,
                                       "reason": reason}, report["violations"])
                        self.assertEqual(report["checkedMethods"], 0)

    def test_valid_alias_and_flags_remain_supported(self):
        for ida_key, source_key in (("methods", "selectors"), ("selectors", "methods")):
            ida = {ida_key: [{"class": "Demo", "selector": "refresh",
                              "kind": "instance", "referencedStrings": ["x"]}]}
            source = {source_key: [{"class": "Demo", "selector": "refresh"},
                                  {"class": "Demo", "selector": "helper"}]}
            result, report = self.run_documents(
                ida, source, "--ignore-not-in-ida", "--allow-unannotated-constants")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(report["checkedMethods"], 2)
            result, report = self.run_documents(ida, source)
            self.assertEqual(result.returncode, 1)
            self.assertEqual({v["kind"] for v in report["violations"]},
                             {"missing-evidence", "not-in-ida"})

    def test_evidence_offset_must_match_method_kind_and_selector(self):
        ida_methods = [
            {"class": "Demo", "selector": "refresh", "kind": "instance", "idaOffset": "0x100"},
            {"class": "Demo", "selector": "refresh", "kind": "class", "idaOffset": "0x200"},
            {"class": "Demo", "selector": "cancel", "kind": "instance", "idaOffset": "0x300"},
        ]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "ida.json"
            source = root / "source.json"
            out = root / "lint.json"
            original.write_text(json.dumps({"methods": ida_methods}))
            for offset, accepted in (("0x100", True), ("0x200", False), ("0x300", False)):
                with self.subTest(offset=offset):
                    implementation = {
                        "class": "Demo",
                        "selector": "refresh",
                        "kind": "instance",
                        "evidence": f"// evidence: ida:{offset}",
                    }
                    source.write_text(json.dumps({"methods": [implementation]}))
                    result = subprocess.run(
                        [sys.executable, str(TOOL), "--ida", str(original),
                         "--source", str(source), "--out", str(out)],
                        capture_output=True,
                        text=True,
                    )
                    self.assertEqual(result.returncode, 0 if accepted else 1, result.stderr)
                    violations = json.loads(out.read_text())["violations"]
                    if accepted:
                        self.assertEqual(violations, [])
                    else:
                        self.assertEqual(violations[0]["kind"], "mismatched-evidence-offset")
                        self.assertEqual(violations[0]["expectedIdaOffset"], "0x100")

    def test_lint(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "ida.json"
            source = root / "source.json"
            out = root / "lint.json"
            original.write_text(
                json.dumps(
                    {
                        "methods": [
                            {
                                "class": "Demo",
                                "selector": "layoutSubviews",
                                "idaOffset": "0x100",
                                "layoutCandidates": [
                                    {"kind": "immediate", "value": "#0x8"}
                                ],
                            },
                            {
                                "class": "Demo",
                                "selector": "setTrivial:",
                                "idaOffset": "0x300",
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
                                "selector": "layoutSubviews",
                                "kind": "instance",
                                "file": "Demo.m",
                                "line": 2,
                                "hookMode": "source",
                                "evidence": None,
                            },
                            {
                                "class": "Demo",
                                "selector": "layoutSubviews",
                                "kind": "instance",
                                "file": "Demo.m",
                                "line": 10,
                                "hookMode": "source",
                                "evidence": "// evidence: ida:0x100",
                            },
                            {
                                "class": "Demo",
                                "selector": "broken",
                                "kind": "instance",
                                "file": "Demo.m",
                                "line": 20,
                                "hookMode": "source",
                                "evidence": None,
                            },
                            {
                                "class": "Demo",
                                "selector": "setTrivial:",
                                "kind": "instance",
                                "file": "Demo.h",
                                "line": 30,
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
                    "--ida", str(original),
                    "--source", str(source),
                    "--out", str(out),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1)
            report = json.loads(out.read_text())
            kinds = {item["kind"] for item in report["violations"]}
            self.assertIn("not-in-ida", kinds)
            self.assertNotIn("missing-evidence", kinds)


if __name__ == "__main__":
    unittest.main()

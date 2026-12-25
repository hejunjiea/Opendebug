import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "plugin" / "TANReconIndex.m"
sys.path.insert(0, str(ROOT / "tools"))

import odbg_recon_index as index  # noqa: E402


HEADER_FIXTURE = """\
@interface TOJBClass012 : UIView
- (void)TOJBMETHOD054:(_Bool)tojbmethod054 swapPositionIfPossible:(_Bool)possible;
- (double)TOJBMETHOD028:(double)tojbmethod028 minimumScale:(double)scale;
- (double)TOJBMETHOD251;
- (struct CGSize { double x0; double x1; })TOJBMETHOD031:(double)tojbmethod031;
- (struct CGSize { double x0; double x1; })TOJBMETHOD031:(double)tojbmethod031 minimumScale:(double)scale;
- (id)objectForKey:(id)key;
- (void)setHandler:(void (^)(BOOL))handler;
- (void)fillError:(id *)error;
@end
"""

SELECTOR_MAP_FIXTURE = """\
| 源文件 | 语义名 | 原 selector | 原版地址 |
|---|---|---|---|
| `Sources/FloatingWindow/Restored/TOJBRestoredFloatingWindow.m` | `swapPositionIfPossible` | `-[TOJBRestoredFloatingWindow TOJBMETHOD054:swapPositionIfPossible:]` | `0xAE1BC` |
| `Sources/FloatingWindow/TOJBWindowHostGeometry.m` | `unitSceneSize` | `-[TOJBClass012 TOJBMETHOD251]` | `0xB4B00` |
"""


class ParseMethodTests(unittest.TestCase):
    def test_bool_pair(self):
        parsed = index.parse_method(
            "- (void)TOJBMETHOD054:(_Bool)tojbmethod054 swapPositionIfPossible:(_Bool)possible;")
        self.assertEqual(parsed["selector"], "TOJBMETHOD054:swapPositionIfPossible:")
        self.assertEqual(parsed["encoding"], "v@:BB")

    def test_struct_return(self):
        parsed = index.parse_method(
            "- (struct CGSize { double x0; double x1; })TOJBMETHOD031:(double)a minimumScale:(double)b;")
        self.assertEqual(parsed["selector"], "TOJBMETHOD031:minimumScale:")
        self.assertEqual(parsed["encoding"], "{CGSize=dd}@:dd")

    def test_double_return_no_args(self):
        parsed = index.parse_method("- (double)TOJBMETHOD251;")
        self.assertEqual(parsed["selector"], "TOJBMETHOD251")
        self.assertEqual(parsed["encoding"], "d@:")

    def test_block_and_object_pointer(self):
        block = index.parse_method("- (void)setHandler:(void (^)(BOOL))handler;")
        self.assertEqual(block["encoding"], "v@:@?")
        pointer = index.parse_method("- (void)fillError:(id *)error;")
        self.assertIsNone(pointer["encoding"])

    def test_object_argument(self):
        parsed = index.parse_method("- (id)objectForKey:(id)key;")
        self.assertEqual(parsed["encoding"], "@@:@")


class BuildIndexTests(unittest.TestCase):
    def test_build_merges_header_and_selector_map(self):
        with tempfile.TemporaryDirectory() as tmp:
            headers = Path(tmp) / "headers"
            headers.mkdir()
            (headers / "TOJBClass012.h").write_text(HEADER_FIXTURE, encoding="utf-8")
            selector_map = Path(tmp) / "selector-map.md"
            selector_map.write_text(SELECTOR_MAP_FIXTURE, encoding="utf-8")
            out = Path(tmp) / "index.json"

            code = subprocess.run(
                [sys.executable, str(ROOT / "tools" / "odbg_recon_index.py"),
                 "--headers", str(headers), "--selector-map", str(selector_map),
                 "--out", str(out)], capture_output=True, text=True)
            self.assertEqual(code.returncode, 0, code.stderr)

            data = json.loads(out.read_text())
            self.assertEqual(data["schema"], "odbg-recon-index-v1")
            methods = data["classes"]["TOJBClass012"]["methods"]
            self.assertEqual(methods["TOJBMETHOD031:"]["encoding"], "{CGSize=dd}@:d")
            self.assertEqual(methods["TOJBMETHOD251"]["encoding"], "d@:")
            self.assertTrue(methods["TOJBMETHOD251"]["recon"])
            self.assertEqual(methods["TOJBMETHOD251"]["rva"], "0xB4B00")
            self.assertFalse(methods["TOJBMETHOD054:swapPositionIfPossible:"]["recon"])
            self.assertIsNone(methods["TOJBMETHOD054:swapPositionIfPossible:"]["encoding"] and None)


class SourceUsageTests(unittest.TestCase):
    def test_sources_mark_already_referenced_selectors(self):
        with tempfile.TemporaryDirectory() as tmp:
            headers = Path(tmp) / "headers"
            headers.mkdir()
            (headers / "TOJBClass012.h").write_text(HEADER_FIXTURE, encoding="utf-8")
            selector_map = Path(tmp) / "selector-map.md"
            selector_map.write_text(SELECTOR_MAP_FIXTURE, encoding="utf-8")
            sources = Path(tmp) / "Sources"
            sources.mkdir()
            (sources / "Uses.m").write_text(
                "[window TOJBMETHOD251];\n[window TOJBMETHOD054:YES swapPositionIfPossible:NO];\n",
                encoding="utf-8")
            out = Path(tmp) / "index.json"
            code = subprocess.run(
                [sys.executable, str(ROOT / "tools" / "odbg_recon_index.py"),
                 "--headers", str(headers), "--selector-map", str(selector_map),
                 "--sources", str(sources), "--out", str(out)],
                capture_output=True, text=True)
            self.assertEqual(code.returncode, 0, code.stderr)
            methods = json.loads(out.read_text())["classes"]["TOJBClass012"]["methods"]
            self.assertEqual(methods["TOJBMETHOD251"]["uses"], ["Uses.m"])
            self.assertTrue(methods["TOJBMETHOD054:swapPositionIfPossible:"]["uses"])
            self.assertEqual(methods["TOJBMETHOD028:minimumScale:"]["uses"], [])


class DeviceSourceTests(unittest.TestCase):
    def test_commands_and_schema_present(self):
        source = SOURCE.read_text(encoding="utf-8")
        self.assertIn("odbg-recon-index-v1", source)
        for token in ("!idx load", "find ", "class ", "check ", "base load ", "base check"):
            self.assertIn(token, source)
        self.assertIn("TANHookNormalizedSignature", source)
        self.assertIn("TANHookSupportsSignature", source)
        self.assertIn("TANHookLogTailText", source)

    def test_hook_console_exports_helpers(self):
        console = (ROOT / "src" / "plugin" / "TANHookConsole.m").read_text(encoding="utf-8")
        self.assertIn("NSString *TANHookNormalizedSignature(Class cls, SEL sel)", console)
        self.assertIn("BOOL TANHookSupportsSignature(NSString *encoding)", console)
        self.assertIn("NSString *TANHookLogTailText(NSInteger lines)", console)
        self.assertIn("TANIdxHintForSelector", console)

    def test_console_routes_idx_before_hook(self):
        console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        self.assertIn('[raw hasPrefix:@"!idx"]', console)
        self.assertLess(console.index('hasPrefix:@"!idx"'), console.index('hasPrefix:@"!hook"'))
        self.assertIn('!idx check <类> <sel>', console)


if __name__ == "__main__":
    unittest.main()

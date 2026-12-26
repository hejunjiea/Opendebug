from collections import Counter
from pathlib import Path
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]
REGISTRATION = re.compile(
    r'OD_CAPABILITY\(@"([a-z_]+)",\s*OD_RISK_(VIEW|CONTROL|SYSTEM),\s*'
    r'@"((?:\\.|[^"\\])*)",\s*@"((?:\\.|[^"\\])*)",\s*([A-Za-z0-9_]+)\)',
    re.S,
)


class Batch4OCRContractTests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def registrations(self):
        rows = []
        for path in list((ROOT / "src/plugin").glob("*.m")) + list(
            (ROOT / "src/daemon").glob("*.m")
        ):
            for match in REGISTRATION.finditer(path.read_text(encoding="utf-8")):
                schema = json.loads('"' + match.group(4) + '"')
                rows.append(
                    {
                        "name": match.group(1),
                        "risk": match.group(2).lower(),
                        "description": match.group(3),
                        "schema": json.loads(schema),
                        "handler": match.group(5),
                        "path": path,
                    }
                )
        return rows

    def batch4_tools(self):
        names = []
        for line in self.read("docs/merge/01-tool-ledger.md").splitlines():
            cells = [cell.strip() for cell in line.split("|")]
            if len(cells) > 8 and cells[1].isdigit() and cells[6] == "4":
                names.append(cells[2])
        return names

    def test_batch4_tools_registered_once_as_view(self):
        names = self.batch4_tools()
        self.assertEqual(set(names), {"ocr_screen", "describe_screen"})
        rows = self.registrations()
        counts = Counter(row["name"] for row in rows)
        self.assertEqual([name for name, count in counts.items() if count > 1], [])
        by_name = {row["name"]: row for row in rows}
        for name in names:
            with self.subTest(tool=name):
                self.assertEqual(by_name[name]["risk"], "view")
                self.assertEqual(by_name[name]["path"].name, "ODOCRCapabilities.m")
                self.assertEqual(by_name[name]["handler"], "ODCap_" + name)

        capability = self.read("src/plugin/ODOCRCapabilities.m")
        self.assertIn('OD_CAPABILITY(@"ocr_screen"', capability)
        self.assertIn('OD_CAPABILITY(@"describe_screen"', capability)
        self.assertIn("ocrScreenWithParams:p request:r", capability)
        self.assertIn("describeScreenWithParams", capability)
        self.assertIn("ODAXExecuteTool", self.read("src/plugin/ODOCRService.m"))

    def test_batch4_schemas_match_mcp_contract(self):
        by_name = {row["name"]: row for row in self.registrations()}
        ocr = by_name["ocr_screen"]["schema"]["properties"]
        self.assertEqual(
            set(ocr),
            {"engine", "languages", "min_confidence", "region", "fast"},
        )
        self.assertEqual(ocr["engine"], {"type": "string", "enum": ["vision", "paddleocr"]})
        self.assertEqual(ocr["languages"], {"type": "array", "items": {"type": "string"}})
        self.assertEqual(ocr["min_confidence"], {"type": "number"})
        self.assertEqual(ocr["fast"], {"type": "boolean"})
        self.assertEqual(set(ocr["region"]["properties"]), {"x", "y", "width", "height"})
        self.assertEqual(set(ocr["region"]["required"]), {"x", "y", "width", "height"})
        for key in ("x", "y", "width", "height"):
            self.assertEqual(ocr["region"]["properties"][key], {"type": "number"})

        describe = by_name["describe_screen"]["schema"]["properties"]
        self.assertEqual(
            set(describe),
            {"include_screenshot", "include_ocr", "engine", "clickable_only"},
        )
        for key in ("include_screenshot", "include_ocr", "clickable_only"):
            self.assertEqual(describe[key], {"type": "boolean"})
        self.assertEqual(describe["engine"], {"type": "string", "enum": ["vision", "paddleocr"]})
        self.assertNotIn("required", by_name["describe_screen"]["schema"])

    def test_ocr_inference_is_isolated_in_worker_process(self):
        # The tweak host only orchestrates: it must never link Vision or Paddle headers.
        plugin_sources = "\n".join(
            path.read_text(encoding="utf-8")
            for path in (ROOT / "src/plugin").glob("*.[hm]*")
        )
        for forbidden in ("VNRecognizeTextRequest", "VNImageRequestHandler", "#import <Vision", "PaddleOCR.h", "#import <onnxruntime", "Ort::", "OrtSession"):
            self.assertNotIn(forbidden, plugin_sources)
        root_makefile = self.read("Makefile")
        self.assertNotIn("ocr-worker", root_makefile.split("after-stage::")[0])
        self.assertIn("tools/stage_ocr_worker.sh", root_makefile)

        worker_main = self.read("ocr-worker/main.mm")
        self.assertIn('@"vision"', worker_main)
        self.assertIn('@"paddleocr"', worker_main)
        self.assertIn("--resources", worker_main)
        self.assertIn("_exit(75)", worker_main)
        worker_make = self.read("ocr-worker/Makefile")
        self.assertIn("TOOL_NAME = odebug-ocr-worker", worker_make)
        self.assertIn("VisionOCR.mm", worker_make)
        self.assertIn("_INSTALL_PATH = /usr/libexec", worker_make)
        self.assertIn("odebug-paddleocr", self.read("ocr-worker/PaddleOCR.mm"))
        self.assertIn("odebug.ocr-worker", self.read("ocr-worker/entitlements.plist"))

    def test_service_orchestration_and_no_cross_engine_fallback(self):
        service = self.read("src/plugin/ODOCRService.m")
        # Exactly one worker invocation: a failure path never retries with the other engine.
        self.assertEqual(service.count("_workerProvider("), 1)
        self.assertIn("Vision OCR failed: ", service)
        self.assertIn("PaddleOCR failed: ", service)
        self.assertIn('@"engine": opt.engine', service)
        self.assertIn('@"orientation": @1', service)
        self.assertIn('@"roi": @[', service)
        self.assertIn("ODOCRPaddleRecognition", service)
        self.assertIn("ODOCRVisionEmptyRecognition", service)
        # describe_screen always assembles a structured payload and marks degraded layers.
        for token in ("accessibility_error", "ocr_error", "screenshot_error", "degraded_components", 'out[@"source"]', 'out[@"degraded"]'):
            self.assertIn(token, service)
        self.assertNotIn("@try", service)
        for field in ("min_confidence", "region", "fast", "languages"):
            self.assertIn(field, service)

    def test_worker_client_resource_limits_and_lifecycle(self):
        client = self.read("src/plugin/ODOCRWorkerClient.m")
        self.assertIn("32u * 1024u * 1024u", client)
        self.assertIn("1024u * 1024u", client)
        self.assertIn("4096", client)
        self.assertIn("MAX(0.05, MIN(120.0, timeout))", client)
        self.assertIn("OCR worker is busy with another request", client)
        self.assertIn("OCR worker returned malformed JSON", client)
        self.assertIn("OCR worker timed out after %.1f seconds", client)
        self.assertIn("POSIX_SPAWN_CLOEXEC_DEFAULT", client)
        self.assertIn("F_SETNOSIGPIPE", client)
        self.assertIn("WNOHANG", client)
        self.assertIn("SIGKILL", client)
        self.assertIn("- (void)shutdown", client)
        # Thread-safe state: the PID getter takes the same lock the request path uses.
        self.assertIn("_lock", client)
        self.assertIn("tryLock", client)

    def test_screen_capture_extensions_for_ocr_and_jpeg(self):
        header = self.read("src/plugin/ODScreenManager.h")
        self.assertIn("ODScreenCaptureJPEGPayload", header)
        self.assertIn("ODScreenCaptureForOCR", header)
        impl = self.read("src/plugin/ODScreenManager.m")
        self.assertIn("ODScreenFixedImage", impl)
        self.assertIn("fixed_width", impl)
        self.assertIn("fixed_height", impl)
        self.assertIn("image/jpeg", impl)
        self.assertIn("24 MB", impl)
        # describe_screen frontmost info is exported from a small header instead of being static.
        self.assertIn("ODAppFrontmostInfo", self.read("src/plugin/ODAppInfo.h"))
        self.assertIn('#import "ODAppInfo.h"', self.read("src/plugin/ODOCRCapabilities.m"))

    def test_capabilities_resolve_worker_and_resources_under_all_jailbreak_roots(self):
        capability = self.read("src/plugin/ODOCRCapabilities.m")
        self.assertIn("/usr/libexec/odebug-ocr-worker", capability)
        self.assertIn("/usr/share/opendebug/paddleocr", capability)
        self.assertIn("/var/jb", capability)
        self.assertIn("/.jbroot-", capability)
        self.assertIn("dispatch_once", capability)
        self.assertIn("ODOCRSharedWorker", capability)

    def test_packaging_stages_worker_models_and_licenses(self):
        script = self.read("tools/stage_ocr_worker.sh")
        for token in ("odebug-ocr-worker", "det.onnx", "rec.onnx", "dictionary.json", "sha256.json", "LICENSE-PaddleOCR", "LICENSE-ONNXRuntime"):
            self.assertIn(token, script)
        self.assertIn("usr/libexec", script)
        self.assertIn("usr/share/opendebug/paddleocr", script)
        third_party = ROOT / "third_party/paddleocr"
        for relative in ("LICENSE-PaddleOCR", "LICENSE-ONNXRuntime", "models/det.onnx", "models/rec.onnx", "models/dictionary.json", "models/sha256.json"):
            self.assertTrue((third_party / relative).is_file(), relative)
        self.assertIn("PaddleOCR", self.read("docs/merge/02-licenses.md"))

    def test_host_tests_present_and_device_free(self):
        for relative in ("tests/test_ocr_service.m", "tests/test_ocr_service.sh", "tests/test_ocr_worker_client.m", "tests/test_ocr_worker_client.sh", "tests/fake_ocr_worker.py"):
            self.assertTrue((ROOT / relative).is_file(), relative)
        for relative in ("tests/test_ocr_service.m", "tests/test_ocr_worker_client.m", "tests/test_ocr_service.sh", "tests/test_ocr_worker_client.sh"):
            text = self.read(relative)
            self.assertNotIn("172.20.10.1", text)
            self.assertNotIn("ios-mcp", text)
            self.assertNotIn("ssh ", text)
        self.assertIn("ODAXRuntime", self.read("tests/test_ocr_service.m"))

    def test_ledger_marks_batch4_done_offline(self):
        ledger = self.read("docs/merge/01-tool-ledger.md")
        for line in ledger.splitlines():
            cells = [cell.strip() for cell in line.split("|")]
            if len(cells) > 8 and cells[1].isdigit() and cells[6] == "4":
                self.assertTrue(cells[8].startswith("真机"), line)
                self.assertIn("批次20", cells[8], line)
        note = next(line for line in ledger.splitlines() if line.startswith("> 初始登记"))
        self.assertIn("批次 4", note)
        self.assertIn("ocr_screen", note)


if __name__ == "__main__":
    unittest.main()

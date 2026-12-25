#!/usr/bin/env python3
"""Contract checks for batch 8: host-side Chinese help, doctor and evidence export."""

import ast
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class Batch8ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mobile = (ROOT / "tools" / "odebug_mobile.py").read_text(encoding="utf-8")
        cls.evidence = (ROOT / "tools" / "odebug_evidence.py").read_text(encoding="utf-8")
        cls.tests = (ROOT / "tests" / "test_odebug_evidence.py").read_text(encoding="utf-8")
        cls.readme = (ROOT / "README.md").read_text(encoding="utf-8")
        cls.tools_readme = (ROOT / "tools" / "README.md").read_text(encoding="utf-8")
        cls.ledger = (ROOT / "docs" / "merge" / "01-tool-ledger.md").read_text(encoding="utf-8")

    def test_files_exist_and_are_stdlib_only(self):
        allowed = {"hashlib", "json", "os", "re", "sys", "time", "zipfile", "pathlib"}
        tree = ast.parse(self.evidence)
        imported = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                imported.update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split(".")[0])
        self.assertTrue(imported)
        self.assertLessEqual(imported, allowed)

        mobile_allowed = {
            "argparse", "base64", "hashlib", "math", "os", "pathlib", "re", "socket",
            "sys", "time", "odebug_evidence",
        }
        mobile_imports = set()
        for node in ast.walk(ast.parse(self.mobile)):
            if isinstance(node, ast.Import):
                mobile_imports.update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                mobile_imports.add(node.module.split(".")[0])
        self.assertLessEqual(mobile_imports, mobile_allowed)
        self.assertTrue((ROOT / "tests" / "test_odebug_evidence.py").is_file())

    def test_evidence_module_scrubs_and_never_stores_token(self):
        self.assertIn("_AUTH_PATTERN", self.evidence)
        self.assertIn('"AUTH ***"', self.evidence)
        self.assertIn('"token_included": False', self.evidence)
        self.assertNotRegex(self.evidence, r'["\']token["\']\s*:')
        self.assertIn("self.sanitize(command)", self.evidence)
        self.assertIn("self.sanitize(response or \"\")", self.evidence)
        self.assertIn("self.sanitize(error)", self.evidence)
        self.assertIn("zipfile.ZipFile", self.evidence)
        self.assertIn("finalize() must be called before export_zip()", self.evidence)
        for group in ('"identity"', '"results"', '"logs"', '"screenshots"'):
            self.assertIn(group, self.evidence)
        for relative in ("results", "logs", "screenshots"):
            self.assertIn(relative, self.evidence)

    def test_mobile_client_wires_recorder_into_exchanges_and_screenshots(self):
        self.assertIn("from odebug_evidence import EvidenceRecorder", self.mobile)
        self.assertIn("def __init__(self, args, recorder=None):", self.mobile)
        self.assertIn("self.recorder = recorder", self.mobile)
        self.assertIn("self.recorder.record_exchange(", self.mobile)
        self.assertIn("self.recorder.save_screenshot(", self.mobile)
        self.assertIn("def screenshot(self, device_path, label=None):", self.mobile)
        self.assertIn('label="before"', self.mobile)
        self.assertIn('label="after"', self.mobile)
        self.assertIn('client.recorder.add_check(', self.mobile)
        self.assertIn('"screen_changed"', self.mobile)
        self.assertIn("duration_ms=", self.mobile)

    def test_main_creates_recorder_and_finalizes_even_on_error(self):
        self.assertIn("if args.evidence_zip and not args.evidence_dir:", self.mobile)
        self.assertIn("recorder = EvidenceRecorder(", self.mobile)
        self.assertIn("recorder.finalize(exit_code=exit_code, error=error_text)", self.mobile)
        self.assertIn("recorder.export_zip(args.evidence_zip)", self.mobile)
        self.assertIn("finally:", self.mobile)
        self.assertIn("_finalize_evidence(recorder, args, exit_code, error_text)", self.mobile)
        self.assertNotRegex(self.mobile, r"print\([^\n]*args\.token")
        self.assertNotRegex(self.mobile, r"print\([^\n]*client\.token")

    def test_doctor_is_read_only_and_chinese(self):
        doctor = self.mobile.split("def command_doctor")[1].split("def _first_matching_line")[0]
        self.assertIn('client.console("!screen")', doctor)
        self.assertIn('client.console("!hid status")', doctor)
        self.assertIn('client.daemon("!ps odebugd")', doctor)
        for forbidden in ("!tap", "!swipe", "!long", "!drag", "!shot", "!open", "!run"):
            self.assertNotIn(forbidden, doctor)
        for phrase in ("OpenDebug 连接检查（只读）", "通过", "失败", "结论：", "连接正常，可以开始操作手机"):
            self.assertIn(phrase, doctor)
        self.assertIn('recorder.set_identity("screen_contract"', doctor)
        self.assertIn('recorder.set_identity("hid_status"', doctor)
        self.assertIn('recorder.set_identity("daemon_process_running"', doctor)

    def test_chinese_help_and_compatibility_outputs(self):
        for phrase in ("用法：", "OpenDebug 电脑端工具", "位置参数", "选项", "显示本帮助并退出", "只读连接检查", "不会写入证据包"):
            self.assertIn(phrase, self.mobile)
        self.assertIn("class _ChineseArgumentParser(argparse.ArgumentParser)", self.mobile)
        for name in ("raw-console", "raw-daemon", "open", "screen", "hid-status", "shot", "get", "tap", "swipe", "long", "drag", "doctor", "smoke"):
            self.assertIn('sub.add_parser("%s"' % name, self.mobile)
        for output in (
            "before: sha256=%s bytes=%d",
            "after: sha256=%s bytes=%d\\nverify: screen changed=%s before_sha256=%s after_sha256=%s",
            "smoke: %-22s %s",
            "OK: screenshot saved %s bytes=%d sha256=%s jpeg=%s",
            "OK: saved %s bytes=%d sha256=%s",
        ):
            self.assertIn(output, self.mobile)
        self.assertIn('"--evidence-dir"', self.mobile)
        self.assertIn('"--evidence-zip"', self.mobile)
        self.assertIn('"--settle"', self.mobile)

    def test_readme_and_tools_readme_document_batch8(self):
        self.assertIn("#### 5.6 主机客户端 `tools/odebug_mobile.py`", self.readme)
        self.assertIn("tools/odebug_mobile.py smoke", self.readme)
        self.assertIn("verify: screen changed=YES", self.readme)
        for token in ("`doctor`", "--evidence-dir", "--evidence-zip", "token_included", "中文帮助", "screenshots/NNN-"):
            self.assertIn(token, self.readme)
        self.assertIn("odebug_evidence.py", self.tools_readme)
        self.assertIn("doctor", self.tools_readme)
        self.assertIn("--evidence-dir/--evidence-zip", self.tools_readme)

    def test_ledger_records_batch8_progress(self):
        row = [line for line in self.ledger.splitlines() if line.startswith("| 电脑工具 `odebug_mobile.py`")]
        self.assertEqual(len(row), 1)
        self.assertIn("批次8", row[0])
        self.assertIn("已实现待验证", row[0])
        self.assertIn("doctor", row[0])
        self.assertIn("odebug_evidence.py", row[0])
        self.assertIn("token_included=false", row[0])
        self.assertIn("批次10", row[0])
        self.assertIn("verify", row[0])
        self.assertIn("## 5. 批次8 说明", self.ledger)

    def test_host_tests_cover_recorder_doctor_and_verify(self):
        for name in (
            "class ScrubTests",
            "class RecorderTests",
            "class ScriptedDevice",
            "test_doctor_success_writes_sanitized_evidence_and_zip",
            "test_doctor_failure_reports_failed_checks_and_exit_code",
            "test_tap_verify_records_before_after_screenshots_and_check",
            "test_tap_verify_unchanged_screen_records_failed_check",
            "test_chinese_help_lists_all_subcommands_and_flags",
        ):
            self.assertIn(name, self.tests)
        self.assertIn("scan_directory(directory, TOKEN)", self.tests)
        self.assertIn("zipfile.ZipFile(archive_path)", self.tests)
        self.assertNotIn("172.20.10.1", self.tests)
        self.assertNotIn("socket.create_connection((\"172.", self.tests)


if __name__ == "__main__":
    unittest.main(verbosity=2)

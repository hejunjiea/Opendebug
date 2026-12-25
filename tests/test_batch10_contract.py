#!/usr/bin/env python3
"""Contract checks for batch 10: reliable, verifiable host evidence export."""

import ast
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


class Batch10ContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.evidence = (ROOT / "tools" / "odebug_evidence.py").read_text(encoding="utf-8")
        cls.mobile = (ROOT / "tools" / "odebug_mobile.py").read_text(encoding="utf-8")
        cls.tests = (ROOT / "tests" / "test_evidence_integrity.py").read_text(encoding="utf-8")
        cls.readme = (ROOT / "README.md").read_text(encoding="utf-8")
        cls.tools_readme = (ROOT / "tools" / "README.md").read_text(encoding="utf-8")
        cls.ledger = (ROOT / "docs" / "merge" / "01-tool-ledger.md").read_text(encoding="utf-8")

    def test_evidence_module_stays_stdlib_only(self):
        allowed = {"hashlib", "json", "os", "re", "sys", "time", "zipfile", "pathlib"}
        imported = set()
        for node in ast.walk(ast.parse(self.evidence)):
            if isinstance(node, ast.Import):
                imported.update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split(".")[0])
        self.assertTrue(imported)
        self.assertLessEqual(imported, allowed)

    def test_recorder_refuses_destination_reuse_and_post_seal_mutation(self):
        self.assertIn('if any(self.directory.iterdir()):', self.evidence)
        self.assertIn("evidence directory must be empty (use a new run directory)", self.evidence)
        self.assertIn("def _require_open(self):", self.evidence)
        self.assertIn("evidence recorder is already finalized", self.evidence)
        for method in ("set_identity", "add_check", "record_exchange", "save_screenshot", "finalize"):
            block = self.evidence.split("def %s(" % method, 1)[1].split("\n    def ", 1)[0]
            self.assertIn("self._require_open()", block, method)

    def test_sealed_evidence_records_sizes_and_hashes_for_managed_groups(self):
        self.assertIn('INTEGRITY_RELATIVE = "integrity/checksums.json"', self.evidence)
        self.assertIn('_MANAGED_ROOTS = ("results", "logs", "screenshots")', self.evidence)
        self.assertIn('"algorithm": "sha256"', self.evidence)
        self.assertIn('"entries": len(checksum_entries)', self.evidence)
        self.assertIn('"sha256": _sha256_bytes(checksum_bytes)', self.evidence)
        self.assertIn('"token_included": False', self.evidence)
        for function in (
            "def verify_evidence_directory(directory):",
            "def verify_evidence_zip(zip_path):",
            "def verify_evidence(target):",
        ):
            self.assertIn(function, self.evidence)

    def test_export_verifies_source_and_archive_then_uses_atomic_replace(self):
        export = self.evidence.split("def export_zip(", 1)[1]
        self.assertIn("verify_evidence_directory(self.directory)", export)
        self.assertIn('zipfile.ZipFile(temporary, "x"', export)
        self.assertIn("verify_evidence_zip(temporary)", export)
        self.assertIn("os.replace(temporary, target)", export)
        self.assertLess(export.index("verify_evidence_zip(temporary)"), export.index("os.replace(temporary, target)"))
        self.assertIn('temporary.unlink()', export)
        self.assertNotIn('ZipFile(target, "w"', export)

    def test_cli_propagates_evidence_failure_as_nonzero_exit(self):
        self.assertIn("def _finalize_evidence(recorder, args, exit_code, error_text):", self.mobile)
        self.assertIn("return exit_code if exit_code != 0 else 1", self.mobile)
        self.assertIn("exit_code = _finalize_evidence(recorder, args, exit_code, error_text)", self.mobile)
        self.assertNotIn("证据写入失败", self.mobile.split("def main(", 1)[1].split("finally:", 1)[0])
        self.assertIn('arguments[0] != "verify"', self.evidence)
        self.assertIn("证据完整性校验通过", self.evidence)

    def test_host_tests_cover_failure_and_tamper_cases(self):
        for name in (
            "test_nonempty_or_file_destination_is_rejected_without_writes",
            "test_closed_recorder_refuses_mutation_and_second_finalize",
            "test_directory_verification_detects_content_missing_extra_and_links",
            "test_verification_detects_manifest_and_checksum_tampering",
            "test_archive_verification_detects_modified_missing_and_extra_entries",
            "test_tampered_source_never_overwrites_existing_archive",
            "test_atomic_replace_failure_preserves_old_archive_and_cleans_temp",
            "test_cli_reports_evidence_failures_without_hiding_command_success",
        ):
            self.assertIn(name, self.tests)
        self.assertIn("side_effect=OSError(\"disk full\")", self.tests)
        self.assertNotIn("172.20.10.1", self.tests)

    def test_docs_and_ledger_describe_verification_and_atomic_export(self):
        for phrase in ("integrity/checksums.json", "空目录", "原子替换", "odebug_evidence.py verify"):
            self.assertIn(phrase, self.readme)
        for phrase in ("checksums.json", "verify", "原子 zip"):
            self.assertIn(phrase, self.tools_readme)
        self.assertIn("## 7. 批次10 说明", self.ledger)
        self.assertIn("integrity/checksums.json", self.ledger)


if __name__ == "__main__":
    unittest.main(verbosity=2)

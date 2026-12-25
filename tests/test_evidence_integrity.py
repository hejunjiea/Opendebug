#!/usr/bin/env python3
"""Offline tests for sealed host evidence: checksums, verification, atomic export."""

import contextlib
import io
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

TOOLS = Path(__file__).resolve().parent.parent / "tools"
if str(TOOLS) not in sys.path:
    sys.path.insert(0, str(TOOLS))

import odebug_evidence  # noqa: E402
import odebug_mobile  # noqa: E402

TOKEN = "integrity-test-token"


def sealed(root, name="run"):
    directory = Path(root) / name
    recorder = odebug_evidence.EvidenceRecorder(
        directory,
        host="127.0.0.1",
        console_port=4321,
        daemon_port=4322,
        token=TOKEN,
        clock=lambda: 2000.0,
    )
    recorder.set_identity("screen_contract", "interactionAllowed=YES")
    recorder.record_exchange("console", "!screen", "OK: screen interactionAllowed=YES")
    recorder.record_exchange("daemon", "!ps odebugd", "pid 123 odebugd")
    recorder.add_check("screen_changed", True, "changed")
    recorder.save_screenshot("after", b"\xff\xd8sealed-jpeg")
    recorder.finalize(exit_code=0)
    return directory


def rewrite_zip(source, target, replacements=None, extra=None, remove=()):
    replacements = replacements or {}
    with zipfile.ZipFile(source, "r") as original, zipfile.ZipFile(
        target, "w", compression=zipfile.ZIP_DEFLATED
    ) as changed:
        for info in original.infolist():
            if info.filename in remove:
                continue
            data = replacements.get(info.filename, original.read(info.filename))
            changed.writestr(info.filename, data)
        for name, data in (extra or {}).items():
            changed.writestr(name, data)


class EvidenceIntegrityTests(unittest.TestCase):
    def test_finalize_seals_managed_files_and_archive_verifies(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = sealed(tmp)
            manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
            integrity = manifest["groups"]["integrity"]
            self.assertEqual(integrity["algorithm"], "sha256")
            self.assertEqual(integrity["file"], "integrity/checksums.json")
            checksums = json.loads((directory / integrity["file"]).read_text(encoding="utf-8"))
            self.assertEqual(integrity["entries"], len(checksums["files"]))
            self.assertEqual(integrity["entries"], 5)
            self.assertEqual(odebug_evidence.verify_evidence_directory(directory), [])
            archive = odebug_evidence.EvidenceRecorder.export_zip(
                _ClosedRecorder(directory), Path(tmp) / "bundle.zip"
            )
            self.assertEqual(odebug_evidence.verify_evidence_zip(archive), [])
            self.assertEqual(odebug_evidence.verify_evidence(archive), [])
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(odebug_evidence.main(["verify", str(archive)]), 0)
            self.assertIn("证据完整性校验通过", output.getvalue())
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(odebug_evidence.main(["verify", str(directory)]), 0)
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(odebug_evidence.main([]), 2)
                self.assertEqual(odebug_evidence.main(["verify", str(Path(tmp) / "absent")]), 1)

    def test_nonempty_or_file_destination_is_rejected_without_writes(self):
        with tempfile.TemporaryDirectory() as tmp:
            existing = Path(tmp) / "existing"
            existing.mkdir()
            sentinel = existing / "keep.txt"
            sentinel.write_text("do-not-touch", encoding="utf-8")
            with self.assertRaises(FileExistsError) as caught:
                odebug_evidence.EvidenceRecorder(
                    existing, host="127.0.0.1", console_port=4321, daemon_port=4322
                )
            self.assertIn("must be empty", str(caught.exception))
            self.assertEqual(sorted(path.name for path in existing.iterdir()), ["keep.txt"])
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "do-not-touch")

            file_target = Path(tmp) / "already-a-file"
            file_target.write_text("file", encoding="utf-8")
            with self.assertRaises(NotADirectoryError):
                odebug_evidence.EvidenceRecorder(
                    file_target, host="127.0.0.1", console_port=4321, daemon_port=4322
                )
            self.assertEqual(file_target.read_text(encoding="utf-8"), "file")

    def test_closed_recorder_refuses_mutation_and_second_finalize(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp) / "run"
            recorder = odebug_evidence.EvidenceRecorder(
                directory, host="127.0.0.1", console_port=4321, daemon_port=4322
            )
            recorder.finalize(exit_code=0)
            before = (directory / "results" / "commands.jsonl").read_bytes()
            operations = [
                lambda: recorder.set_identity("host", "elsewhere"),
                lambda: recorder.add_check("later", True),
                lambda: recorder.record_exchange("console", "!tap 1 1", "OK: accepted"),
                lambda: recorder.save_screenshot("later", b"\xff\xd8late"),
                lambda: recorder.finalize(exit_code=1),
            ]
            for operation in operations:
                with self.assertRaises(RuntimeError):
                    operation()
            self.assertEqual((directory / "results" / "commands.jsonl").read_bytes(), before)
            self.assertEqual(sorted(path.name for path in (directory / "screenshots").iterdir()), [])
            self.assertEqual(odebug_evidence.verify_evidence_directory(directory), [])
            archive = recorder.export_zip()
            self.assertEqual(odebug_evidence.verify_evidence_zip(archive), [])

    def test_directory_verification_detects_content_missing_extra_and_links(self):
        with tempfile.TemporaryDirectory() as tmp:
            changed = sealed(tmp, "changed")
            (changed / "logs" / "console.log").write_text("edited", encoding="utf-8")
            problems = odebug_evidence.verify_evidence_directory(changed)
            self.assertTrue(any("已变化: logs/console.log" in item for item in problems), problems)

            missing = sealed(tmp, "missing")
            (missing / "screenshots" / "001-after.jpg").unlink()
            problems = odebug_evidence.verify_evidence_directory(missing)
            self.assertTrue(any("缺少受管证据文件: screenshots/001-after.jpg" in item for item in problems), problems)

            extra = sealed(tmp, "extra")
            (extra / "logs" / "extra.log").write_text("surprise", encoding="utf-8")
            problems = odebug_evidence.verify_evidence_directory(extra)
            self.assertTrue(any("未登记的受管文件: logs/extra.log" in item for item in problems), problems)

            linked = sealed(tmp, "linked")
            (linked / "screenshots" / "001-after.jpg").unlink()
            (linked / "screenshots" / "001-after.jpg").symlink_to(linked / "logs" / "console.log")
            problems = odebug_evidence.verify_evidence_directory(linked)
            self.assertTrue(any("符号链接: screenshots/001-after.jpg" in item for item in problems), problems)

    def test_verification_detects_manifest_and_checksum_tampering(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = sealed(tmp, "manifest")
            manifest_path = directory / "manifest.json"
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            manifest["token_included"] = True
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            problems = odebug_evidence.verify_evidence_directory(directory)
            self.assertTrue(any("token_included=false" in item for item in problems), problems)

            checksum_dir = sealed(tmp, "checksum")
            checksum_path = checksum_dir / "integrity" / "checksums.json"
            checksum_path.write_bytes(checksum_path.read_bytes() + b"\n")
            problems = odebug_evidence.verify_evidence_directory(checksum_dir)
            self.assertTrue(any("完整性清单的 SHA-256" in item for item in problems), problems)

            unsafe = sealed(tmp, "unsafe")
            checksum_file = unsafe / "integrity" / "checksums.json"
            data = json.loads(checksum_file.read_text(encoding="utf-8"))
            data["files"][0]["path"] = "../outside.txt"
            raw = (json.dumps(data) + "\n").encode("utf-8")
            checksum_file.write_bytes(raw)
            manifest_file = unsafe / "manifest.json"
            manifest = json.loads(manifest_file.read_text(encoding="utf-8"))
            manifest["groups"]["integrity"]["sha256"] = odebug_evidence._sha256_bytes(raw)
            manifest_file.write_text(json.dumps(manifest), encoding="utf-8")
            problems = odebug_evidence.verify_evidence_directory(unsafe)
            self.assertTrue(any("不安全或越界的路径" in item for item in problems), problems)

    def test_archive_verification_detects_modified_missing_and_extra_entries(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = sealed(tmp)
            good = Path(tmp) / "good.zip"
            with zipfile.ZipFile(good, "w", compression=zipfile.ZIP_DEFLATED) as archive:
                for path in [directory / "manifest.json", directory / "integrity" / "checksums.json"]:
                    archive.write(path, path.relative_to(directory).as_posix())
                for group in ("results", "logs", "screenshots"):
                    for path in sorted((directory / group).rglob("*")):
                        if path.is_file():
                            archive.write(path, path.relative_to(directory).as_posix())
            self.assertEqual(odebug_evidence.verify_evidence_zip(good), [])

            modified = Path(tmp) / "modified.zip"
            rewrite_zip(good, modified, replacements={"logs/daemon.log": b"tampered"})
            problems = odebug_evidence.verify_evidence_zip(modified)
            self.assertTrue(any("压缩包条目内容校验失败: logs/daemon.log" in item for item in problems), problems)

            missing = Path(tmp) / "missing.zip"
            rewrite_zip(good, missing, remove=("screenshots/001-after.jpg",))
            problems = odebug_evidence.verify_evidence_zip(missing)
            self.assertTrue(any("压缩包缺少受管证据文件: screenshots/001-after.jpg" in item for item in problems), problems)

            extra = Path(tmp) / "extra.zip"
            rewrite_zip(good, extra, extra={"notes.txt": b"unexpected"})
            problems = odebug_evidence.verify_evidence_zip(extra)
            self.assertTrue(any("未预期的顶层文件: notes.txt" in item for item in problems), problems)

            unsafe = Path(tmp) / "unsafe.zip"
            rewrite_zip(good, unsafe, extra={"../escape.txt": b"unexpected"})
            problems = odebug_evidence.verify_evidence_zip(unsafe)
            self.assertTrue(any("压缩包包含不安全路径: ../escape.txt" in item for item in problems), problems)

            linked = Path(tmp) / "linked.zip"
            rewrite_zip(good, linked)
            with zipfile.ZipFile(linked, "a") as archive:
                entry = zipfile.ZipInfo("logs/alias.log")
                entry.external_attr = 0o120777 << 16
                archive.writestr(entry, "logs/console.log")
            problems = odebug_evidence.verify_evidence_zip(linked)
            self.assertTrue(any("压缩包包含符号链接条目: logs/alias.log" in item for item in problems), problems)

            not_zip = Path(tmp) / "not.zip"
            not_zip.write_bytes(b"not a zip archive")
            self.assertTrue(odebug_evidence.verify_evidence_zip(not_zip))

    def test_tampered_source_never_overwrites_existing_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = sealed(tmp)
            target = Path(tmp) / "existing.zip"
            target.write_bytes(b"previous-good-archive")
            with (directory / "logs" / "daemon.log").open("a", encoding="utf-8") as handle:
                handle.write("tampered")
            recorder = odebug_evidence.EvidenceRecorder(
                Path(tmp) / "unused", host="127.0.0.1", console_port=4321, daemon_port=4322
            )
            recorder._closed = True
            recorder.directory = directory
            with self.assertRaises(OSError) as caught:
                recorder.export_zip(target)
            self.assertIn("证据目录完整性校验失败", str(caught.exception))
            self.assertEqual(target.read_bytes(), b"previous-good-archive")
            self.assertEqual([path.name for path in Path(tmp).glob(".*.tmp")], [])

    def test_atomic_replace_failure_preserves_old_archive_and_cleans_temp(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = sealed(tmp)
            archive_path = Path(tmp) / "bundle.zip"
            archive_path.write_bytes(b"previous")
            recorder = odebug_evidence.EvidenceRecorder(
                Path(tmp) / "unused", host="127.0.0.1", console_port=4321, daemon_port=4322
            )
            recorder._closed = True
            recorder.directory = directory
            with mock.patch.object(odebug_evidence.os, "replace", side_effect=OSError("disk full")):
                with self.assertRaises(OSError):
                    recorder.export_zip(archive_path)
            self.assertEqual(archive_path.read_bytes(), b"previous")
            self.assertEqual([path.name for path in Path(tmp).glob(".*.tmp")], [])

    def test_cli_reports_evidence_failures_without_hiding_command_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            existing = Path(tmp) / "nonempty"
            existing.mkdir()
            sentinel = existing / "keep.txt"
            sentinel.write_text("keep", encoding="utf-8")
            errors = io.StringIO()
            with contextlib.redirect_stderr(errors):
                code = odebug_mobile.main(
                    ["--token", TOKEN, "--evidence-dir", str(existing), "doctor"]
                )
            self.assertEqual(code, 1)
            self.assertIn("evidence directory must be empty", errors.getvalue())
            self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep")

            directory = Path(tmp) / "sealed"
            archive = Path(tmp) / "sealed.zip"
            responses = {
                "console": "OK: screen\ninteractionAllowed=YES\ntouchscreenService=YES senderID=1",
                "daemon": "pid 123 odebugd",
            }
            errors = io.StringIO()
            output = io.StringIO()
            with mock.patch.object(odebug_mobile.MobileClient, "console", return_value=responses["console"]), mock.patch.object(
                odebug_mobile.MobileClient, "daemon", return_value=responses["daemon"]
            ), mock.patch.object(
                odebug_evidence.EvidenceRecorder, "export_zip", side_effect=OSError("disk full")
            ):
                with contextlib.redirect_stderr(errors), contextlib.redirect_stdout(output):
                    code = odebug_mobile.main(
                        [
                            "--host", "127.0.0.1",
                            "--token", TOKEN,
                            "--evidence-dir", str(directory),
                            "--evidence-zip", str(archive),
                            "doctor",
                        ]
                    )
            self.assertEqual(code, 1)
            self.assertIn("证据已保存", output.getvalue())
            self.assertIn("证据压缩包写入失败", errors.getvalue())
            self.assertFalse(archive.exists())
            self.assertEqual(odebug_evidence.verify_evidence_directory(directory), [])


class _ClosedRecorder:
    """Minimal view that delegates export_zip without creating another directory."""

    def __init__(self, directory):
        self.directory = Path(directory)
        self._closed = True

    export_zip = odebug_evidence.EvidenceRecorder.export_zip


if __name__ == "__main__":
    unittest.main(verbosity=2)

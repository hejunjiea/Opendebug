#!/usr/bin/env python3
"""Regression coverage for executable modes in restored rollback packages."""

from __future__ import annotations

import hashlib
import io
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
POSTINST = ROOT / "layout/DEBIAN/postinst"
TOOL = ROOT / "tools/odebug_rollback_repack.py"
EXECUTABLES = (
    "usr/bin/odebugd",
    "usr/libexec/odebug-ensure-safe-marker",
    "usr/libexec/odebug-rescue",
    "usr/libexec/odebug_rescue_launcher",
)


class RollbackPackagingTests(unittest.TestCase):
    def test_postinst_restores_modes_before_signing_and_launching(self) -> None:
        source = POSTINST.read_text()
        function = source.index("ensure_executable() {")
        first_probe = source.index('if [ -x /var/jb/usr/libexec/odebug-ensure-safe-marker ]')
        first_sign = source.index('sign_for_launchd "$RESCUE_HELPER_SOURCE"')
        self.assertLess(function, first_probe)
        self.assertLess(first_probe, first_sign)
        sign_body = source[source.index("sign_for_launchd() {"):source.index("\nsign_for_launchd ", source.index("sign_for_launchd() {"))]
        self.assertIn('ensure_executable "$sign_bin" || return 1', sign_body)
        self.assertLess(sign_body.index('ensure_executable "$sign_bin"'), sign_body.index('"$LDID" -S'))
        self.assertIn('if [ -f "$candidate/usr/bin/odebugd" ]; then', source)
        self.assertNotIn('if [ -x "$candidate/usr/bin/odebugd" ]; then', source)
        self.assertIn('chmod 0755 "$executable_path"', source)
        self.assertIn('ensure_executable "$package_executable" || true', source)

    @unittest.skipUnless(shutil.which("dpkg-deb"), "requires dpkg-deb")
    def test_repack_restores_executable_modes_without_mutating_source_tree(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            staging = base / "rollback"
            (staging / "DEBIAN").mkdir(parents=True)
            (staging / "DEBIAN/control").write_text(
                "Package: com.tanyou.odebug\nVersion: 1.0.203-1+debug\n"
                "Architecture: iphoneos-arm64e\nMaintainer: test\nDescription: fixture\n"
            )
            (staging / "DEBIAN/postrm").write_text("#!/bin/sh\nexit 0\n")
            (staging / "DEBIAN/postrm").chmod(0o755)
            (staging / "DEBIAN/postinst").write_text("#!/bin/sh\nexit 1\n")
            (staging / "DEBIAN/postinst").chmod(0o644)
            expected = {}
            for name in EXECUTABLES:
                path = staging / name
                path.parent.mkdir(parents=True, exist_ok=True)
                data = (name + " fixture payload\n").encode()
                path.write_bytes(data)
                path.chmod(0o644)  # the defective archive's mode
                expected[name] = hashlib.sha256(data).hexdigest()
            settings = staging / "Library/PreferenceBundles/OpenDebugSettings.bundle/OpenDebugSettings.plist"
            settings.parent.mkdir(parents=True)
            settings.write_text("unchanged settings\n")
            settings.chmod(0o644)
            filter_link = staging / "Library/MobileSubstrate/DynamicLibraries/ODebug.plist"
            filter_link.parent.mkdir(parents=True)
            os.symlink("/var/mobile/Library/Preferences/com.tanyou.opendebug.settings.plist", filter_link)
            output = base / "fixed.deb"
            result = subprocess.run(
                [sys.executable, str(TOOL), "--staging", str(staging), "--out", str(output),
                 "--postinst", str(POSTINST)],
                check=True, capture_output=True, text=True,
            )
            self.assertIn("已恢复可执行权限", result.stdout)
            self.assertIn("SHA256:", result.stdout)
            raw = subprocess.check_output(["dpkg-deb", "--fsys-tarfile", str(output)])
            with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
                members = {m.name.removeprefix("./"): m for m in archive.getmembers()}
                for name, digest in expected.items():
                    member = members[name]
                    self.assertEqual(stat.S_IMODE(member.mode), 0o755, name)
                    self.assertEqual(hashlib.sha256(archive.extractfile(member).read()).hexdigest(), digest)
                    # Repacking a copy cannot change the source backup.
                    self.assertEqual(stat.S_IMODE((staging / name).stat().st_mode), 0o644)
                self.assertEqual(stat.S_IMODE(members[str(settings.relative_to(staging))].mode), 0o644)
                self.assertEqual(members[str(filter_link.relative_to(staging))].linkname, os.readlink(filter_link))
            restored = subprocess.check_output(["dpkg-deb", "--ctrl-tarfile", str(output)])
            with tarfile.open(fileobj=io.BytesIO(restored), mode="r:") as archive:
                member = archive.getmember("./postinst")
                self.assertEqual(stat.S_IMODE(member.mode), 0o755)
                self.assertEqual(archive.extractfile(member).read(), POSTINST.read_bytes())
            refused = subprocess.run(
                [sys.executable, str(TOOL), "--staging", str(staging), "--out", str(output)],
                check=False, capture_output=True, text=True,
            )
            self.assertNotEqual(refused.returncode, 0)


if __name__ == "__main__":
    unittest.main()

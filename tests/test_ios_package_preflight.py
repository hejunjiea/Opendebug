#!/usr/bin/env python3

import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch


ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

from ios_package_preflight import parse_control  # noqa: E402
import ios_package_preflight as preflight  # noqa: E402


class IosPackagePreflightTests(unittest.TestCase):
    def test_xz_package_with_disabled_filter(self):
        def run(args):
            output = ""
            if args[:2] == ["ar", "t"]:
                output = "debian-binary\ncontrol.tar.xz\ndata.tar.xz\n"
            elif args[:2] == ["dpkg-deb", "-e"]:
                (Path(args[-1]) / "control").write_text("Package: com.example.demo\n")
            elif args[:2] == ["dpkg-deb", "-x"]:
                directory = Path(args[-1]) / "Library/MobileSubstrate/DynamicLibraries"
                directory.mkdir(parents=True)
                (directory / "Demo.dylib").write_bytes(b"fixture")
                (directory / "Demo.plist.off").write_bytes(
                    plistlib.dumps({"Filter": {"Bundles": ["com.apple.Preferences"]}})
                )
            elif args[0] == "lipo":
                output = "arm64 arm64e"
            elif args[0] == "otool":
                output = "LC_CODE_SIGNATURE"
            return CompletedProcess(args, 0, output, "")

        with tempfile.TemporaryDirectory() as temporary:
            deb = Path(temporary) / "demo.deb"
            report = Path(temporary) / "report.json"
            deb.write_bytes(b"fixture")
            argv = ["preflight", "--deb", str(deb), "--out", str(report)]
            with patch.object(preflight, "run", side_effect=run), patch.object(
                sys, "argv", argv
            ):
                result = preflight.main()
            data = json.loads(report.read_text())
            self.assertEqual(0, result, data["checks"])
            self.assertEqual(0, data["activeFilterCount"])
            self.assertEqual(1, data["disabledFilterCount"])

    def test_gzip_probe_checked_before_device_use(self):
        for mode, bundles, postinst, expected in [
            (0o644, ["com.apple.Preferences"], False, (True, True, True, True)),
            (0o600, ["com.apple.Preferences"], False, (False, True, True, False)),
            (0o644, ["com.apple.Preferences", "com.apple.springboard"], True,
             (True, False, False, False)),
        ]:
            with self.subTest(mode=mode, bundles=bundles, postinst=postinst):
                def run(args):
                    output = ""
                    if args[:2] == ["ar", "t"]:
                        output = "debian-binary\ncontrol.tar.gz\ndata.tar.gz\n"
                    elif args[:2] == ["dpkg-deb", "-e"]:
                        metadata = Path(args[-1])
                        (metadata / "control").write_text("Package: com.example.probe\n")
                        if postinst:
                            (metadata / "postinst").write_text("#!/bin/sh\n")
                    elif args[:2] == ["dpkg-deb", "-x"]:
                        folder = Path(args[-1]) / "Library/MobileSubstrate/DynamicLibraries"
                        folder.mkdir(parents=True)
                        (folder / "Probe.dylib").write_bytes(b"fixture")
                        (folder / "Probe.dylib").chmod(0o755)
                        filter_file = folder / "Probe.plist"
                        filter_file.write_bytes(plistlib.dumps({"Filter": {"Bundles": bundles}}))
                        filter_file.chmod(mode)
                    elif args[0] == "lipo":
                        output = "arm64 arm64e"
                    elif args[0] == "otool":
                        output = "LC_CODE_SIGNATURE"
                    return CompletedProcess(args, 0, output, "")
                with tempfile.TemporaryDirectory() as tmp:
                    deb = Path(tmp) / "probe.deb"
                    output = Path(tmp) / "report.json"
                    deb.write_bytes(bytes(64001))
                    argv = ["preflight", "--deb", str(deb), "--out", str(output),
                            "--expect-probe-bundle", "com.apple.Preferences"]
                    with patch.object(preflight, "run", side_effect=run), patch.object(sys, "argv", argv):
                        status = preflight.main()
                    result = json.loads(output.read_text())
                    keys = ("probeFilterMode", "probeFilterExclusiveBundle", "probeNoMaintainerScripts")
                    self.assertEqual(tuple(result["checks"][key] for key in keys) + (result["allPass"],),
                                     expected)
                    self.assertEqual(status, 0 if expected[-1] else 1)
                    self.assertEqual(result["mcpWritePlan"]["parts"], 3)
                    self.assertFalse(result["deviceInstallPerformed"])

    def test_parse_multiline_control(self):
        fields = parse_control(
            "Package: com.example.demo\n"
            "Version: 1.2.3-4\n"
            "Description: Short\n"
            " first line\n"
            " second line\n"
        )
        self.assertEqual(fields["Package"], "com.example.demo")
        self.assertEqual(fields["Version"], "1.2.3-4")
        self.assertEqual(fields["Description"], "Short\n first line\n second line")


if __name__ == "__main__":
    unittest.main()

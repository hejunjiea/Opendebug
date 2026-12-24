#!/usr/bin/env python3

import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_re_settings_audit.py"


class SettingsAuditTests(unittest.TestCase):
    def test_classifies_declared_and_runtime_only_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plist = root / "Settings.plist"
            plist.write_bytes(
                plistlib.dumps(
                    {
                        "items": [
                            {"key": "wiredKey", "cell": "PSSwitchCell"},
                            {"key": "unwiredKey", "cell": "PSSwitchCell"},
                        ]
                    }
                )
            )
            preferences = root / "Preferences"
            preferences.mkdir()
            (preferences / "Controller.m").write_text(
                '@interface Demo : NSObject\n'
                '@end\n'
                '@implementation Demo\n'
                '- (void)save { [self write:@"wiredKey"]; }\n'
                '@end\n',
                encoding="utf-8",
            )
            runtime = root / "Runtime"
            runtime.mkdir()
            (runtime / "Hook.xm").write_text(
                'static BOOL enabled(void) {\n'
                '    return [[NSUserDefaults standardUserDefaults] boolForKey:@"wiredKey"];\n'
                '}\n'
                'static BOOL experiment(void) {\n'
                '    return [[NSUserDefaults standardUserDefaults] boolForKey:@"runtimeOnlyKey"];\n'
                '}\n'
                'static void nonPreferences(NSDictionary *dictionary, id object) {\n'
                '    id value = [dictionary objectForKey:@"dictionaryField"];\n'
                '    id keyValue = [object valueForKey:@"kvcField"];\n'
                '}\n',
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(plist),
                    "--source",
                    f"producer={preferences}",
                    "--source",
                    f"reader={runtime}",
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 1, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(report["schema"], "odebug-re-settings-audit-v1")
            statuses = {item["key"]: item["status"] for item in report["keys"]}
            self.assertEqual(statuses["wiredKey"], "WIRED")
            self.assertEqual(statuses["unwiredKey"], "UNWIRED")
            self.assertEqual(statuses["runtimeOnlyKey"], "RUNTIME_ONLY")
            self.assertNotIn("dictionaryField", statuses)
            self.assertNotIn("kvcField", statuses)
            self.assertEqual(report["unwired"], ["unwiredKey"])

    def test_reports_cross_process_domain_and_notification_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plist = root / "Settings.plist"
            plist.write_bytes(
                plistlib.dumps({"items": [{"key": "wiredKey"}]})
            )
            preferences = root / "Preferences"
            preferences.mkdir()
            (preferences / "Writer.m").write_text(
                'static NSString *domain = @"com.example.reborn";\n'
                'static NSString *note = @"com.example.reborn-updated";\n'
                '[domain synchronize];\n'
                '[note post];\n',
                encoding="utf-8",
            )
            runtime = root / "Runtime"
            runtime.mkdir()
            (runtime / "Reader.m").write_text(
                '// com.example.reborn com.example.reborn-updated\n'
                'static NSString *oldDomain = @"com.example.old";\n'
                'static NSString *oldNote = @"com.example.old-updated";\n'
                'BOOL enabled = [defaults boolForKey:@"wiredKey"];\n',
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(plist),
                    "--source",
                    f"producer={preferences}",
                    "--source",
                    f"reader={runtime}",
                    "--expect-domain",
                    "com.example.reborn",
                    "--expect-notification",
                    "com.example.reborn-updated",
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 1, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(report["unwired"], [])
            mismatches = {
                (item["kind"], item["name"], item["status"])
                for item in report["channelMismatches"]
            }
            self.assertIn(
                ("domain", "com.example.reborn", "WRITER_ONLY"),
                mismatches,
            )
            self.assertIn(
                ("notification", "com.example.reborn-updated", "WRITER_ONLY"),
                mismatches,
            )

    def test_resolves_common_derived_key_prefix_readers(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plist = root / "Animation.plist"
            plist.write_bytes(
                plistlib.dumps(
                    {
                        "items": [
                            {"key": "unified_show.mass"},
                            {"key": "unified_show.stiffness"},
                            {"key": "unified_show.damping"},
                        ]
                    }
                )
            )
            runtime = root / "Runtime"
            runtime.mkdir()
            (runtime / "Animation.m").write_text(
                'TOJBSpringPreset preset = TOJBSharedSpringPreset(@"unified_show", 1.0, 360.0, 18.0);\n',
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(plist),
                    "--source",
                    f"reader={runtime}",
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(report["unwired"], [])
            self.assertEqual(report["statusCounts"], {"WIRED": 3})

    def test_runtime_only_alone_is_reported_without_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plist = root / "Empty.plist"
            plist.write_bytes(plistlib.dumps({"items": []}))
            runtime = root / "Runtime"
            runtime.mkdir()
            (runtime / "Reader.m").write_text(
                'BOOL enabled = [defaults boolForKey:@"otherPageKey"];\n',
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(plist),
                    "--source",
                    f"reader={runtime}",
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(report["runtimeOnly"], ["otherPageKey"])

    def test_explicit_ui_only_key_is_not_reported_as_unwired(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            plist = root / "Settings.plist"
            plist.write_bytes(
                plistlib.dumps(
                    {
                        "items": [
                            {"key": "uiOnlyKey"},
                            {"key": "runtimeKey"},
                        ]
                    }
                )
            )
            runtime = root / "Runtime"
            runtime.mkdir()
            (runtime / "Reader.m").write_text(
                'BOOL runtime = [defaults boolForKey:@"runtimeKey"];\n',
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(plist),
                    "--source",
                    f"reader={runtime}",
                    "--ui-only-key",
                    "uiOnlyKey",
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            statuses = {item["key"]: item["status"] for item in report["keys"]}
            self.assertEqual(statuses["uiOnlyKey"], "UI_ONLY")
            self.assertEqual(statuses["runtimeKey"], "WIRED")
            self.assertEqual(report["unwired"], [])
            self.assertEqual(report["uiOnly"], ["uiOnlyKey"])

    def test_profile_supplies_relative_paths_and_ui_only_evidence(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            config = root / "config"
            config.mkdir()
            plist = root / "Settings.plist"
            plist.write_bytes(
                plistlib.dumps(
                    {
                        "items": [
                            {"key": "uiOnlyKey"},
                            {"key": "runtimeKey"},
                        ]
                    }
                )
            )
            writer = root / "Writer"
            writer.mkdir()
            (writer / "Writer.m").write_text(
                'static NSString *domain = @"com.example.reborn";\n'
                'static NSString *note = @"com.example.reborn-updated";\n',
                encoding="utf-8",
            )
            reader = root / "Runtime"
            reader.mkdir()
            (reader / "Reader.m").write_text(
                'static NSString *domain = @"com.example.reborn";\n'
                'static NSString *note = @"com.example.reborn-updated";\n'
                'BOOL runtime = [defaults boolForKey:@"runtimeKey"];\n',
                encoding="utf-8",
            )
            profile = config / "audit-profile.json"
            profile.write_text(
                json.dumps(
                    {
                        "schema": "odebug-re-settings-profile-v1",
                        "plists": ["../Settings.plist"],
                        "sources": {
                            "producer": ["../Writer"],
                            "reader": ["../Runtime"],
                        },
                        "expectedDomains": ["com.example.reborn"],
                        "expectedNotifications": [
                            "com.example.reborn-updated"
                        ],
                        "uiOnlyKeys": {
                            "uiOnlyKey": "placeholder cell verified in original UI"
                        },
                    }
                ),
                encoding="utf-8",
            )
            out = root / "audit.json"

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--profile",
                    str(profile),
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
            )

            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(report["profile"], str(profile.resolve()))
            statuses = {item["key"]: item["status"] for item in report["keys"]}
            self.assertEqual(statuses["uiOnlyKey"], "UI_ONLY")
            self.assertEqual(statuses["runtimeKey"], "WIRED")
            self.assertEqual(report["unwired"], [])
            self.assertEqual(report["channelMismatches"], [])
            self.assertEqual(
                report["uiOnlyReasons"]["uiOnlyKey"],
                "placeholder cell verified in original UI",
            )
            self.assertEqual(report["plists"], [str(plist.resolve())])


if __name__ == "__main__":
    unittest.main()

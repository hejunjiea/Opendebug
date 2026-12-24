#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_re_compare.py"
sys.path.insert(0, str(ROOT / "tools"))
import odebug_re_compare


def evidence(pid: int, implementation: str, geometry: str, include_vc: bool = True):
    records = [
        {
            "command": "!re module TrollOpen",
            "output": f"pid={pid} modules=2\nimplementation={implementation}\n",
            "truncated": False,
        },
        {
            "command": "!re snapshot 0x{0:x} layout".format(pid * 4096),
            "output": f"object=0x{pid:x} geometry={geometry}\nraw=00112233\n",
            "truncated": False,
        },
    ]
    if include_vc:
        records.append(
            {
                "command": "!re vc top",
                "output": f"view=CardView frame={geometry}\n",
                "truncated": False,
            }
        )
    return {
        "format": "odebug-re-evidence-v1",
        "name": "notification-card",
        "process": "SpringBoard",
        "bundleIdentifier": "com.apple.springboard",
        "bootSessionID": f"BOOT-{pid}",
        "inputs": {
            "title": "Message",
            "message": "Body",
            "icon": "AppIcon",
            "appName": "Demo",
        },
        "records": records,
    }


class CompareTests(unittest.TestCase):
    def run_compare(self, original, replica, scenario):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original_path = root / "original.json"
            replica_path = root / "replica.json"
            scenario_path = root / "scenario.json"
            original_path.write_text(json.dumps(original), encoding="utf-8")
            replica_path.write_text(json.dumps(replica), encoding="utf-8")
            scenario_path.write_text(json.dumps(scenario), encoding="utf-8")
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(original_path),
                    str(replica_path),
                    "--scenario",
                    str(scenario_path),
                ],
                capture_output=True,
                text=True,
            )
            report = json.loads(result.stdout)
            return result.returncode, report

    def test_ignores_addresses_pid_and_implementation(self):
        scenario = {
            "name": "notification-card",
            "required_inputs": ["title", "message", "icon", "appName"],
            "required_commands": ["!re module", "!re snapshot", "!re vc"],
        }
        code, report = self.run_compare(
            evidence(123, "0x100001234", "360x64"),
            evidence(456, "0x200009abc", "360x64"),
            scenario,
        )
        self.assertEqual(code, 0)
        self.assertEqual(report["status"], "match")
        self.assertEqual(report["summary"]["differences"], 0)

    def test_reports_confirmed_geometry_difference(self):
        code, report = self.run_compare(
            evidence(123, "0x100001234", "360x64"),
            evidence(456, "0x200009abc", "360x65"),
            {"name": "notification-card"},
        )
        self.assertEqual(code, 1)
        self.assertEqual(report["status"], "different")
        differences = report["differences"]
        self.assertTrue(
            any(item.get("field") == "frame" for item in differences),
            differences,
        )

    def test_business_hex_values_are_not_treated_as_addresses(self):
        original = evidence(123, "0x100001234", "360x64")
        replica = evidence(456, "0x200009abc", "360x64")
        original["records"][0]["output"] += "reason=0x0001 level=0x0004\n"
        replica["records"][0]["output"] += "reason=0x0002 level=0x0008\n"
        code, report = self.run_compare(
            original,
            replica,
            {
                "name": "runtime-values",
                "required_commands": ["!re module", "!re snapshot", "!re vc"],
            },
        )
        self.assertEqual(code, 1)
        self.assertEqual(report["status"], "different")
        self.assertTrue(
            any(item.get("field") == "level" for item in report["differences"])
        )

    def test_ignores_run_metadata_but_still_requires_declared_inputs(self):
        original = evidence(123, "0x100001234", "360x64")
        replica = evidence(456, "0x200009abc", "360x64")
        original["inputs"].update({"runId": "baseline-1", "stage": "original"})
        replica["inputs"].update({"runId": "replica-9", "stage": "replica"})
        scenario = {
            "name": "f03-edge-hover",
            "required_inputs": ["title", "runId", "stage"],
            "ignored_inputs": ["runId", "stage"],
            "required_commands": ["!re module", "!re snapshot", "!re vc"],
        }
        code, report = self.run_compare(original, replica, scenario)
        self.assertEqual(code, 0)
        self.assertEqual(report["status"], "match")
        self.assertEqual(report["summary"]["differences"], 0)

        del replica["inputs"]["runId"]
        code, report = self.run_compare(original, replica, scenario)
        self.assertEqual(code, 3)
        self.assertEqual(report["status"], "pending")
        self.assertTrue(
            any(item.get("input") == "runId" for item in report["pending"])
        )

    def test_required_input_values(self):
        for value in (None, "", " \t\n", "UNKNOWN", " unknown "):
            for side in ("both", "original", "replica"):
                with self.subTest(value=value, side=side):
                    original = evidence(1, "impl", "360x64")
                    replica = evidence(1, "impl", "360x64")
                    original["inputs"]["pid"] = value if side != "replica" else 123
                    replica["inputs"]["pid"] = value if side != "original" else 456
                    code, report = self.run_compare(original, replica, {
                        "required_inputs": ["pid"], "ignored_inputs": ["pid"],
                    })
                    self.assertEqual(code, 3)
                    self.assertEqual(report["status"], "pending")
                    self.assertEqual(report["pending"][0]["input"], "pid")

    def test_optional_placeholders_and_required_falsy_values_are_valid(self):
        for value in (None, "", "UNKNOWN", 0, False):
            with self.subTest(value=value):
                original = evidence(1, "impl", "360x64")
                replica = evidence(1, "impl", "360x64")
                original["inputs"]["flag"] = value
                replica["inputs"]["flag"] = value
                scenario = {"required_inputs": ["flag"]} if value is False or value == 0 else {}
                code, report = self.run_compare(original, replica, scenario)
                self.assertEqual(code, 0)
                self.assertEqual(report["status"], "match")

    def test_rejects_invalid_ignored_inputs_shape(self):
        for value in (None, "runId", {"runId": True}):
            with self.subTest(value=value), self.assertRaisesRegex(
                ValueError, "scenario.ignored_inputs"
            ):
                odebug_re_compare.compare_documents(
                    evidence(1, "impl", "360x64"),
                    evidence(2, "impl", "360x64"),
                    {"ignored_inputs": value},
                )
    def test_missing_required_command_is_pending(self):
        scenario = {
            "name": "notification-card",
            "required_commands": ["!re module", "!re vc"],
        }
        code, report = self.run_compare(
            evidence(123, "0x100001234", "360x64"),
            evidence(123, "0x100001234", "360x64", include_vc=False),
            scenario,
        )
        self.assertEqual(code, 3)
        self.assertEqual(report["status"], "pending")
        self.assertTrue(report["pending"])

    def recovery_sample(self, **overrides):
        sample = {
            "time": 1797177800,
            "pid": 19207,
            "daemon": 12596,
            "normal": True,
            "modules": ["A.dylib"],
            "deviceHash": "a" * 64,
            "bootHash": "b" * 64,
            "reports": {"SpringBoard": ["old.ips"]},
            "reportsComplete": True,
        }
        sample.update(overrides)
        return sample

    def test_compare_recovery_matches_only_complete_stable_identity(self):
        before = self.recovery_sample()
        after = dict(before, time=1797177900)
        result = odebug_re_compare.compare_recovery(before, after)
        self.assertEqual(result["status"], "match")
        self.assertNotIn("old.ips", json.dumps(result))

    def test_compare_recovery_marks_state_changes_different(self):
        base = self.recovery_sample()
        cases = (
            (dict(base, reports={"SpringBoard": ["old.ips", "new.ips"]}), "new report"),
            (dict(base, reports={"SpringBoard": []}), "report removed"),
            (dict(base, daemon=12597), "daemon change"),
            (dict(base, pid=19208), "PID change"),
            (dict(base, normal=False), "non-normal state"),
            (dict(base, modules=["A.dylib", "B.dylib"]), "module change"),
        )
        for changed, label in cases:
            with self.subTest(label=label):
                after = dict(changed, time=1797177900)
                self.assertEqual(
                    odebug_re_compare.compare_recovery(base, after)["status"],
                    "different",
                )

    def test_compare_recovery_pending_for_incomplete_or_uncomparable_evidence(self):
        base = self.recovery_sample()
        cases = (
            (dict(base, time=1797177700), "time reversal"),
            ({key: value for key, value in base.items() if key != "pid"}, "missing field"),
            (dict(base, reportsComplete=False), "incomplete report scan"),
            (dict(base, deviceHash="c" * 64), "different device"),
            (dict(base, bootHash="c" * 64), "different boot"),
        )
        for changed, label in cases:
            with self.subTest(label=label):
                after = dict(changed, time=1797177900) if label != "time reversal" else changed
                self.assertEqual(
                    odebug_re_compare.compare_recovery(base, after)["status"],
                    "pending",
                )

    def test_compare_recovery_incident_is_sanitized_and_writer_stays_unknown(self):
        before = self.recovery_sample()
        after = dict(before, time=1797177900)
        incident = {
            "stat": "0 1797177923 mobile mobile 644 /private/var/mobile/.eksafemode",
            "watchdog": "2026-12-14 00:05:24 +0800 12596 detected marker /private/tmp/private.log",
        }
        result = odebug_re_compare.compare_recovery(before, after, incident)
        self.assertIsNone(result["incident"]["writer"])
        self.assertEqual(result["incident"]["detectionDeltaSeconds"], 1)
        self.assertEqual(result["status"], "match")
        during = odebug_re_compare.compare_recovery(before, dict(after, time=1797177930), incident)
        self.assertIn("incidentInWindow", during["changes"])
        self.assertEqual(during["status"], "different")
        invalid = dict(incident, watchdog="unknown")
        self.assertEqual(odebug_re_compare.compare_recovery(before, after, invalid)["status"], "pending")
        rendered = json.dumps(result)
        for private_value in (incident["stat"], incident["watchdog"], ".eksafemode", "private.log", "a" * 64, "b" * 64):
            self.assertNotIn(private_value, rendered)
        self.assertNotIn("old.ips", rendered)

    def test_compare_recovery_series_detects_transient_changes_and_keeps_fields(self):
        base = self.recovery_sample()
        end = dict(base, time=1797178100)
        cases = (
            ([base, self.recovery_sample(time=1797177900, normal=False), end], "markerObserved"),
            ([base, self.recovery_sample(time=1797177900,
                reports={"SpringBoard": ["old.ips", "transient.ips"]}), end], "reports"),
            ([base, self.recovery_sample(time=1797177900, pid=19208), end], "pid"),
        )
        for samples, changed_field in cases:
            with self.subTest(changed_field=changed_field):
                result = odebug_re_compare.compare_recovery_series(samples)
                self.assertEqual(result["status"], "different")
                self.assertIn(changed_field, result["changes"])
                self.assertNotIn("old.ips", json.dumps(result))
                self.assertNotIn("transient.ips", json.dumps(result))
                self.assertNotIn("a" * 64, json.dumps(result))

    def test_compare_recovery_series_pending_on_bad_order_missing_data_or_too_few(self):
        first = self.recovery_sample()
        second = self.recovery_sample(time=1797177900)
        cases = (
            ([first], "one sample"),
            ([first, dict(second, time=1797177700)], "time reversal"),
            ([first, {key: value for key, value in second.items() if key != "daemon"}],
             "missing field"),
        )
        for samples, label in cases:
            with self.subTest(label=label):
                self.assertEqual(
                    odebug_re_compare.compare_recovery_series(samples)["status"],
                    "pending",
                )

    def test_compare_recovery_series_reports_sample_and_gap_statistics(self):
        times = (1797177800, 1797177830, 1797177900, 1797178100)
        samples = [self.recovery_sample(time=value) for value in times]
        result = odebug_re_compare.compare_recovery_series(samples)
        self.assertEqual(result["status"], "match")
        self.assertEqual(result["sampleCount"], 4)
        self.assertEqual(result["elapsedSeconds"], times[-1] - times[0])
        self.assertEqual(result["maxGapSeconds"], 200)
        rendered = json.dumps(result)
        self.assertNotIn("old.ips", rendered)
        self.assertNotIn("a" * 64, rendered)


if __name__ == "__main__":
    unittest.main()

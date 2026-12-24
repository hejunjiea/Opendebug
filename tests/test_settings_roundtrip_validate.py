#!/usr/bin/env python3

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import odebug_settings_roundtrip_validate as validate


SHA_A = "a" * 64
SHA_B = "b" * 64
SHA_C = "c" * 64


def matrix():
    entries = [
        {
            "id": "ORD-A",
            "openingOrder": "original-to-replica",
            "samePreferencesPidRequired": True,
            "entries": [
                {"rootClass": "TOJRootListController"},
                {"rootClass": "TRPRootListController"},
            ],
        },
        {
            "id": "ORD-B",
            "openingOrder": "replica-to-original",
            "samePreferencesPidRequired": True,
            "entries": [
                {"rootClass": "TRPRootListController"},
                {"rootClass": "TOJRootListController"},
            ],
        },
    ]
    pages = [
        {
            "id": page_id,
            "entryPath": "Plugins > TrollOpen",
            "visibleArtifactRequired": True,
        }
        for page_id in (
            "UI-ROOT",
            "UI-APPEARANCE",
            "UI-DYNAMIC-ISLAND",
            "UI-MENU",
            "UI-TRIGGER",
            "UI-SPLIT",
            "UI-ANIMATION",
            "UI-HARDWARE",
            "UI-NOTIFICATION-PERSISTENT",
        )
    ]
    f19 = [
        {
            "id": action,
            "action": action,
            "freshReaderRequired": True,
            "originalDomainHashRequired": True,
            "visibleArtifactRequired": True,
        }
        for action in validate.F19_ACTIONS
    ]
    return {
        "schema": validate.MATRIX_SCHEMA,
        "name": "settings-one-roundtrip",
        "candidate": {
            "package": "com.replica.tojb",
            "version": "2.0.1",
            "packageSha256": "<sha256>",
            "sourcePrefsSha256": "<sha256>",
            "rollbackPackageSha256": "<sha256>",
        },
        "writeProbe": {
            "key": "floatingKeyboardWindowCornerRadius",
            "before": 30,
            "written": 31,
            "restored": 30,
        },
        "settingsOrderCases": entries,
        "pageCases": pages,
        "f19Cases": f19,
        "requiredCoverage": {
            "sourceRestored": True,
            "compiledIntoPackage": True,
            "hostLoaded": True,
            "visibleBehavior": True,
        },
        "runPolicy": {
            "oneDevice": True,
            "onePreferencesPidForBothOrders": True,
            "originalBaselineBeforeReplicaExclusive": True,
            "restoreBeforePass": True,
            "noBackgroundPreferenceEval": True,
        },
    }


def artifact(pid=300):
    return {
        "kind": "screenshot",
        "path": "stage/screenshot.png",
        "sha256": SHA_B,
        "direction": "portrait",
        "viewport": "430x932pt",
        "entryPath": "Plugins > TrollOpen",
        "packageSha256": SHA_A,
        "pid": pid,
    }


def domain_hashes(changed="original"):
    other = "replica" if changed == "original" else "original"
    return {
        "original": {
            "before": SHA_B if changed == "original" else SHA_C,
            "after": SHA_C if changed == "original" else SHA_C,
        },
        "replica": {
            "before": SHA_B if changed == "replica" else SHA_C,
            "after": SHA_C if changed == "replica" else SHA_C,
        },
    }


def stage(name, pid):
    replica = name == "replica"
    hosts = {}
    for index, host_name in enumerate(validate.HOST_NAMES):
        hosts[host_name] = {
            "pid": pid + index,
            "originalCount": 0 if replica else 1,
            "replicaCount": 1 if replica else 0,
            "helperOriginalCount": (
                0
                if replica or host_name != "SpringBoard"
                else 1
            ),
            "helperReplicaCount": 0,
        }
    return {
        "stage": name,
        "packageSha256": SHA_A,
        "prefsSha256": SHA_B,
        "activeOriginalPackageSha256": SHA_C,
        "evidenceDir": f"evidence/{name}",
        "safeMode": False,
        "crashReports": 0,
        "hosts": hosts,
    }


def order_entry(root_class, domain):
    return {
        "entryLabel": "TrollOpen 复刻" if domain == "replica" else "TrollOpen",
        "rootClass": root_class,
        "domain": domain,
        "domainHashes": domain_hashes(domain),
        "writeProbe": {
            "key": "floatingKeyboardWindowCornerRadius",
            "before": 30,
            "written": 31,
            "restored": 30,
        },
        "artifact": artifact(),
    }


def valid_result():
    pages = []
    for page_id in (
        "UI-ROOT",
        "UI-APPEARANCE",
        "UI-DYNAMIC-ISLAND",
        "UI-MENU",
        "UI-TRIGGER",
        "UI-SPLIT",
        "UI-ANIMATION",
        "UI-HARDWARE",
        "UI-NOTIFICATION-PERSISTENT",
    ):
        pages.append(
            {
                "id": page_id,
                "entryPath": "Plugins > TrollOpen",
                "stages": {
                    name: {
                        "artifact": artifact(
                            101
                            if name == "original"
                            else 300
                            if name == "replica"
                            else 401
                        )
                    }
                    for name in validate.STAGE_NAMES
                },
            }
        )
    f19 = []
    for action in validate.F19_ACTIONS:
        hashes = domain_hashes("replica")
        if action in {"restore-cancel", "reset-cancel", "backup", "corrupt-backup", "empty-backup"}:
            hashes["replica"]["after"] = hashes["replica"]["before"]
        f19.append(
            {
                "action": action,
                "prefsPid": 300,
                "visibleResult": "observed",
                "backupSha256": SHA_C,
                "domainHashes": hashes,
                "freshReaderObserved": True,
                "rollbackVerified": True,
                "artifact": artifact(),
            }
        )
    return {
        "schema": validate.RESULT_SCHEMA,
        "runId": "20261126T010203Z-iphone",
        "packageSha256": SHA_A,
        "prefsSha256": SHA_B,
        "rollbackPackageSha256": SHA_C,
        "device": {
            "connectionHost": "192.0.2.10",
            "udidHash": SHA_C,
            "machine": "iPhone16,2",
            "ios": "17.2.1",
            "jailbreak": "roothide",
            "bootSessionId": "boot-session",
            "operator": "device-operator",
        },
        "openDebug": {
            "reRunSha256": SHA_A,
            "threeLibraryVerifySha256": SHA_A,
            "packagePreflightSha256": SHA_A,
            "roundtripValidatorSha256": SHA_A,
        },
        "stages": [
            stage("original", 100),
            stage("replica", 299),
            stage("restored", 400),
        ],
        "settingsOrderCases": [
            {
                "openingOrder": "original-to-replica",
                "prefsPid": 300,
                "entries": [
                    order_entry("TOJRootListController", "original"),
                    order_entry("TRPRootListController", "replica"),
                ],
            },
            {
                "openingOrder": "replica-to-original",
                "prefsPid": 300,
                "entries": [
                    order_entry("TRPRootListController", "replica"),
                    order_entry("TOJRootListController", "original"),
                ],
            },
        ],
        "pageCases": pages,
        "f19Cases": f19,
        "preTestSnapshot": {
            "originalDomainSha256": SHA_C,
            "replicaDomainSha256": SHA_C,
            "backupSha256": SHA_C,
            "choicySha256": SHA_B,
        },
        "recovery": {
            "status": "PASS",
            "originalRuntimeRestored": True,
            "replicaRuntimeAbsent": True,
            "preferencesDomainsRestored": True,
            "backupFileRestored": True,
            "choicyRestored": True,
            "noSafeMode": True,
            "noNewCrash": True,
            "originalDomainSha256": SHA_C,
            "replicaDomainSha256": SHA_C,
            "backupSha256": SHA_C,
            "choicySha256": SHA_B,
        },
        "coverage": {
            "sourceRestored": True,
            "compiledIntoPackage": True,
            "hostLoaded": True,
            "visibleBehavior": True,
        },
    }


class BackupSnapshotTests(unittest.TestCase):
    def check_case(self, snapshots, expected, required=False):
        result = valid_result()
        case = next(c for c in result['f19Cases'] if c['action'] == 'reset-cancel')
        if snapshots is not None:
            case['backupSnapshots'] = snapshots
        plan = matrix()
        next(c for c in plan['f19Cases'] if c['action'] == 'reset-cancel')['backupSnapshotsRequired'] = required
        errors = validate.validate_result(result, plan)
        self.assertEqual(expected, not errors, errors)

    def test_legacy(self):
        self.check_case(None, True)

    def test_required_missing(self):
        self.check_case(None, False, True)

    def test_unchanged(self):
        self.check_case({'before': {'original': SHA_A, 'replica': 'ABSENT'}, 'after': {'original': SHA_A, 'replica': 'ABSENT'}}, True, True)

    def test_mutations(self):
        for domain in ('original', 'replica'):
            for before, after in ((SHA_A, SHA_B), (SHA_A, 'ABSENT'), ('ABSENT', SHA_A)):
                with self.subTest(domain=domain, before=before, after=after):
                    pair = {phase: {'original': SHA_A, 'replica': SHA_A} for phase in ('before', 'after')}
                    pair['before'][domain] = before
                    pair['after'][domain] = after
                    self.check_case(pair, False)

    def test_missing_and_invalid(self):
        for pair in ({}, {'before': {}}, {'after': {}}, {'before': {'original': SHA_A}, 'after': {'original': SHA_A}}):
            with self.subTest(pair=pair):
                self.check_case(pair, False)
        for invalid in ('UNKNOWN', 'READ_FAILED', None, '', {}, 42):
            for phase in ('before', 'after'):
                for domain in ('original', 'replica'):
                    pair = {p: {'original': SHA_A, 'replica': SHA_A} for p in ('before', 'after')}
                    pair[phase][domain] = invalid
                    self.check_case(pair, False)


class SettingsRoundtripValidatorTests(unittest.TestCase):
    def test_artifact_pid_must_be_a_positive_integer(self):
        for bad_pid in (True, 1.0):
            with self.subTest(pid=bad_pid):
                candidate = artifact(pid=bad_pid)
                errors = []
                validate.validate_artifact(
                    candidate, "artifact", candidate["packageSha256"], 1, errors,
                )
                self.assertIn("artifact.pid: must be a positive integer", errors)

                result = valid_result()
                pages = result["pageCases"]
                pages[0]["stages"]["replica"]["artifact"]["pid"] = bad_pid
                errors = validate.validate_result(result)
                self.assertTrue(any(
                    "pageCases[0].stages.replica.artifact.pid: must be a positive integer" in error
                    for error in errors
                ), errors)

    def test_post_restore_readback_enforces_each_entry_baseline(self):
        plan = matrix()
        result = valid_result()
        self.assertEqual(validate.validate_result(result, plan), [])
        plan["requirePostRestoreDomainHashes"] = True
        errors = validate.validate_result(result, plan)
        self.assertEqual(sum("postRestoreDomainHashes: required" in e for e in errors), 4)

        for order in result["settingsOrderCases"]:
            for entry in order["entries"]:
                entry["postRestoreDomainHashes"] = {
                    role: entry["domainHashes"][role]["before"]
                    for role in ("original", "replica")
                }
        self.assertEqual(validate.validate_result(result, plan), [])
        entry = result["settingsOrderCases"][0]["entries"][0]
        entry["postRestoreDomainHashes"]["original"] = "f" * 64
        errors = validate.validate_result(result, plan)
        self.assertTrue(any("postRestoreDomainHashes.original: must equal" in e for e in errors))

    def test_post_restore_requirement_must_be_boolean(self):
        plan = matrix()
        plan["requirePostRestoreDomainHashes"] = "true"
        self.assertIn("requirePostRestoreDomainHashes: must be boolean",
                      validate.validate_matrix(plan))

    def test_swapped_domain_roles_rejected_for_both_orders(self):
        for index in range(2):
            with self.subTest(order=index):
                result = valid_result()
                for entry in result["settingsOrderCases"][index]["entries"]:
                    entry["domain"] = "replica" if entry["domain"] == "original" else "original"
                    entry["domainHashes"] = domain_hashes(entry["domain"])
                errors = []
                validate.validate_settings_orders(result, errors)
                self.assertTrue(any("domain: must match rootClass" in e for e in errors), errors)

    def test_distinct_roots_may_share_screenshot(self):
        result = valid_result()
        errors = []
        validate.validate_settings_orders(result, errors)
        self.assertEqual([], errors)

    def test_target_domain_must_change(self):
        result = valid_result()
        entry = result["settingsOrderCases"][0]["entries"][0]
        hashes = entry["domainHashes"][entry["domain"]]
        hashes["after"] = hashes["before"]
        errors = []
        validate.validate_settings_orders(result, errors)
        self.assertTrue(any("write must change hash" in e for e in errors), errors)

    def test_matrix_requires_both_orderings_and_all_f19_actions(self):
        value = matrix()
        self.assertEqual([], validate.validate_matrix(value))
        value["settingsOrderCases"][1]["openingOrder"] = "original-to-replica"
        errors = validate.validate_matrix(value)
        self.assertTrue(any("each opening order" in error for error in errors))
        value = matrix()
        value["f19Cases"].pop()
        errors = validate.validate_matrix(value)
        self.assertTrue(any("f19Cases" in error for error in errors))

    def test_valid_result_requires_same_preferences_pid_across_orders(self):
        result = valid_result()
        self.assertEqual([], validate.validate_result(result))
        result["settingsOrderCases"][1]["prefsPid"] = 301
        errors = validate.validate_result(result)
        self.assertTrue(any("same Preferences PID" in error for error in errors))
        self.assertFalse(
            any("replica-stage Preferences PID" in error for error in errors)
        )

    def test_replica_ui_pid_may_differ_from_shared_order_pid(self):
        result = valid_result()
        result["stages"][1]["hosts"]["Preferences"]["pid"] = 302
        for page in result["pageCases"]:
            page["stages"]["replica"]["artifact"]["pid"] = 302

        self.assertEqual([], validate.validate_result(result))

    def test_result_rejects_missing_hash_artifact_and_unrestored_data(self):
        result = valid_result()
        result["settingsOrderCases"][0]["entries"][0]["domainHashes"]["replica"][
            "after"
        ] = "d" * 64
        result["f19Cases"][0]["artifact"]["sha256"] = ""
        result["recovery"]["replicaDomainSha256"] = SHA_A
        errors = validate.validate_result(result)
        self.assertTrue(any("must remain unchanged" in error for error in errors))
        self.assertTrue(any("artifact.sha256" in error for error in errors))
        self.assertTrue(
            any("recovery.replicaDomainSha256" in error for error in errors)
        )

    def test_cli_writes_machine_readable_failure_report(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            matrix_path = root / "matrix.json"
            result_path = root / "result.json"
            out_path = root / "report.json"
            matrix_path.write_text(json.dumps(matrix()), encoding="utf-8")
            invalid = valid_result()
            invalid["stages"] = []
            result_path.write_text(json.dumps(invalid), encoding="utf-8")
            result = validate.main(
                [
                    "--matrix",
                    str(matrix_path),
                    "--result",
                    str(result_path),
                    "--out",
                    str(out_path),
                ]
            )
            self.assertEqual(1, result)
            report = json.loads(out_path.read_text())
            self.assertEqual("fail", report["status"])
            self.assertTrue(report["errors"])

    def test_template_contains_all_frozen_page_and_f19_cases(self):
        template = validate.result_template(matrix())
        self.assertEqual(
            {
                "UI-ROOT",
                "UI-APPEARANCE",
                "UI-DYNAMIC-ISLAND",
                "UI-MENU",
                "UI-TRIGGER",
                "UI-SPLIT",
                "UI-ANIMATION",
                "UI-HARDWARE",
                "UI-NOTIFICATION-PERSISTENT",
            },
            {case["id"] for case in template["pageCases"]},
        )
        self.assertEqual(
            set(validate.F19_ACTIONS),
            {case["action"] for case in template["f19Cases"]},
        )
        self.assertEqual(
            "REPLACE_WITH_REPLICA_PREFERENCES_PID",
            template["settingsOrderCases"][0]["prefsPid"],
        )

    def test_cli_rejects_result_bound_to_different_package(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            matrix_path = root / "matrix.json"
            result_path = root / "result.json"
            out_path = root / "report.json"
            frozen_matrix = matrix()
            frozen_matrix["candidate"]["packageSha256"] = SHA_A
            frozen_matrix["candidate"]["sourcePrefsSha256"] = SHA_B
            matrix_path.write_text(json.dumps(frozen_matrix), encoding="utf-8")
            result = valid_result()
            result_path.write_text(json.dumps(result), encoding="utf-8")
            self.assertEqual(
                0,
                validate.main(
                    [
                        "--matrix",
                        str(matrix_path),
                        "--result",
                        str(result_path),
                        "--out",
                        str(out_path),
                    ]
                ),
            )
            result["packageSha256"] = SHA_C
            result_path.write_text(json.dumps(result), encoding="utf-8")
            self.assertEqual(
                1,
                validate.main(
                    [
                        "--matrix",
                        str(matrix_path),
                        "--result",
                        str(result_path),
                        "--out",
                        str(out_path),
                    ]
                ),
            )
            report = json.loads(out_path.read_text())
            self.assertTrue(
                any("frozen matrix DEB" in error for error in report["errors"])
            )



class InspectBackupCliTests(unittest.TestCase):
    def run_cli(self, *args):
        import subprocess
        return subprocess.run([sys.executable, '-B', str(ROOT / 'tools' / 'odebug_settings_roundtrip_validate.py'), *map(str, args)], capture_output=True, text=True, timeout=5)

    def test_classifications_and_privacy(self):
        import hashlib
        import plistlib
        fixtures = [('EMPTY_FILE', b''), ('INVALID_PLIST', b'private-invalid-content'),
                    ('NON_DICTIONARY', plistlib.dumps(['private-value'])),
                    ('EMPTY_DICTIONARY', plistlib.dumps({})),
                    ('EMPTY_DICTIONARY', plistlib.dumps({}, fmt=plistlib.FMT_BINARY)),
                    ('DICTIONARY', plistlib.dumps({'private-key': 'private-value'}))]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'backup'
            for state, data in fixtures:
                with self.subTest(state=state, size=len(data)):
                    path.write_bytes(data)
                    result = self.run_cli('--inspect-backup', path)
                    self.assertEqual(0, result.returncode, result.stderr)
                    self.assertEqual({'state': state, 'size': len(data), 'sha256': hashlib.sha256(data).hexdigest()}, json.loads(result.stdout))
                    self.assertNotIn('private', result.stdout + result.stderr)
            path.unlink()
            result = self.run_cli('--inspect-backup', path)
            self.assertEqual(0, result.returncode)
            self.assertEqual({'state': 'ABSENT', 'size': None, 'sha256': None}, json.loads(result.stdout))
            result = self.run_cli('--inspect-backup', directory)
            self.assertNotEqual(0, result.returncode)
            self.assertEqual({'state': 'UNREADABLE', 'size': None, 'sha256': None}, json.loads(result.stdout))

    def test_distinguishes_dangling_link_from_absent_backup(self):
        with tempfile.TemporaryDirectory() as directory:
            link = Path(directory) / "backup.plist"
            target = Path(directory) / "target.plist"
            link.symlink_to(target)

            result = self.run_cli("--inspect-backup", link)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(json.loads(result.stdout), {
                "state": "UNREADABLE", "size": None, "sha256": None,
            })

            target.touch()
            result = self.run_cli("--inspect-backup", link)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)["state"], "EMPTY_FILE")

    def test_fifo_is_unreadable_without_waiting_for_a_writer(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "backup.plist"
            os.mkfifo(path)
            result = self.run_cli("--inspect-backup", path)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(json.loads(result.stdout), {
                "state": "UNREADABLE", "size": None, "sha256": None,
            })

    def test_compare_backup_preserves_types_without_revealing_values(self):
        import plistlib

        with tempfile.TemporaryDirectory() as directory:
            backup = Path(directory) / "backup.plist"
            current = Path(directory) / "current.plist"
            backup.write_bytes(plistlib.dumps({"private-key": [True, 2]}))
            current.write_bytes(plistlib.dumps(
                {"private-key": [True, 2]}, fmt=plistlib.FMT_BINARY,
            ))
            result = self.run_cli("--compare-backup", backup, current)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(result.stdout)
            self.assertTrue(report["equal"])
            self.assertNotEqual(report["backup"]["sha256"], report["current"]["sha256"])
            self.assertNotIn("private-key", result.stdout + result.stderr)

            for value in ({"private-key": [1, 2]}, {"private-key": [True, 2.0]}, []):
                current.write_bytes(plistlib.dumps(value))
                result = self.run_cli("--compare-backup", backup, current)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertFalse(json.loads(result.stdout)["equal"])
            current.unlink()
            result = self.run_cli("--compare-backup", backup, current)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(json.loads(result.stdout)["current"]["state"], "ABSENT")

    def test_compare_rejects_malformed_dates_and_excessive_nesting(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "backup.plist"
            for body in (
                "<date>invalid-date</date>",
                "<array>" * 1500 + "<string>x</string>" + "</array>" * 1500,
            ):
                path.write_text(
                    "<plist version='1.0'><dict><key>value</key>"
                    + body + "</dict></plist>",
                    encoding="utf-8",
                )
                result = self.run_cli("--compare-backup", path, path)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(result.stderr, "")
                self.assertFalse(json.loads(result.stdout)["equal"])

    def test_byte_and_semantic_classification(self):
        import plistlib
        from unittest.mock import patch
        with tempfile.TemporaryDirectory() as directory:
            a, b = Path(directory) / 'a', Path(directory) / 'b'
            secret = {'private-key': ['private-value', True, 2]}
            xml = plistlib.dumps(secret)
            cases = [
                (xml, xml, True, True, 'IDENTICAL', 0),
                (xml, plistlib.dumps(secret, fmt=plistlib.FMT_BINARY), False, True, 'SERIALIZATION_ONLY', 0),
                (xml, plistlib.dumps({'private-key': ['private-value', 1, 2]}), False, False, 'SEMANTIC_DIFFERENCE', 1),
                (b'private-invalid', b'private-invalid', True, False, 'UNCOMPARABLE', 1),
                (b'', b'', True, False, 'UNCOMPARABLE', 1),
            ]
            for left, right, byte_equal, equal, classification, code in cases:
                a.write_bytes(left)
                b.write_bytes(right)
                result = self.run_cli('--compare-backup', a, b)
                report = json.loads(result.stdout)
                self.assertEqual(result.returncode, code)
                self.assertIs(report['fileBytesEqual'], byte_equal)
                self.assertIs(report['equal'], equal)
                self.assertEqual(report['classification'], classification)
                self.assertNotIn('private', result.stdout + result.stderr)
                self.assertEqual(a.read_bytes(), left)
                self.assertEqual(b.read_bytes(), right)
            b.unlink()
            for unavailable in (b, Path(directory)):
                report, code = validate.compare_backup(a, unavailable)
                self.assertIsNone(report['fileBytesEqual'])
                self.assertEqual(report['classification'], 'UNCOMPARABLE')
                self.assertEqual(code, 1)
            # 权限拒绝必须通过安全读取路径处理，不能由摘要或空值推导相等。
            with patch.object(validate.os, 'open', side_effect=PermissionError):
                report, code = validate.compare_backup(a, a)
            self.assertIsNone(report['fileBytesEqual'])
            self.assertEqual(report['backup']['state'], 'UNREADABLE')
            self.assertEqual(code, 1)

    def test_compare_preserves_signed_zero_for_keyboard_offsets(self):
        import plistlib

        with tempfile.TemporaryDirectory() as directory:
            backup = Path(directory) / "backup.plist"
            current = Path(directory) / "current.plist"
            key = "floatingKeyboardControllerOffsetY"
            backup.write_bytes(plistlib.dumps({key: -0.0}))
            current.write_bytes(plistlib.dumps({key: +0.0}))
            result = self.run_cli("--compare-backup", backup, current)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertEqual(json.loads(result.stdout)["classification"], "SEMANTIC_DIFFERENCE")
            self.assertNotIn(key, result.stdout + result.stderr)

            current.write_bytes(plistlib.dumps({key: -0.0}, fmt=plistlib.FMT_BINARY))
            result = self.run_cli("--compare-backup", backup, current)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)["classification"], "SERIALIZATION_ONLY")

    def test_exclusive_and_legacy_required_matrix(self):
        for option in ('--matrix', '--result', '--write-template', '--out'):
            result = self.run_cli('--inspect-backup', 'unused', option, 'unused')
            self.assertEqual(2, result.returncode)
            self.assertEqual('', result.stdout)
        self.assertEqual(2, self.run_cli().returncode)

if __name__ == "__main__":
    unittest.main()

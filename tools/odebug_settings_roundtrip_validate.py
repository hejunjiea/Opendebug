#!/usr/bin/env python3
"""Validate a frozen settings one-roundtrip plan and its device evidence."""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import plistlib
import re
import stat
from pathlib import Path
from typing import Any
from xml.parsers.expat import ExpatError


MATRIX_SCHEMA = "tojb-settings-one-roundtrip-matrix-v1"
RESULT_SCHEMA = "tojb-settings-one-roundtrip-result-v1"
REPORT_SCHEMA = "odebug-settings-roundtrip-validation-v1"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
STAGE_NAMES = ("original", "replica", "restored")
HOST_NAMES = ("SpringBoard", "Preferences", "mediaserverd")
OPENING_ORDERS = ("original-to-replica", "replica-to-original")
EXPECTED_ROOT_ORDER = {
    "original-to-replica": ("TOJRootListController", "TRPRootListController"),
    "replica-to-original": ("TRPRootListController", "TOJRootListController"),
}
F19_ACTIONS = (
    "backup",
    "restore-cancel",
    "restore-valid",
    "corrupt-backup",
    "empty-backup",
    "reset-cancel",
    "reset-confirm",
)


def load_object(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"{path} root must be an object")
    return value


def object_at(value: Any, path: str, errors: list[str]) -> dict[str, Any]:
    current = value
    for part in path.split("."):
        if not isinstance(current, dict) or part not in current:
            errors.append(f"{path}: missing object")
            return {}
        current = current[part]
    if not isinstance(current, dict):
        errors.append(f"{path}: must be an object")
        return {}
    return current


def value_at(value: Any, path: str, errors: list[str]) -> Any:
    current = value
    for part in path.split("."):
        if not isinstance(current, dict) or part not in current:
            errors.append(f"{path}: missing")
            return None
        current = current[part]
    return current


def require_text(value: Any, path: str, errors: list[str]) -> None:
    if not isinstance(value, str) or not value.strip():
        errors.append(f"{path}: must be non-empty text")


def require_sha256(value: Any, path: str, errors: list[str]) -> None:
    if not isinstance(value, str) or not SHA256_RE.fullmatch(value):
        errors.append(f"{path}: must be a lowercase SHA-256")


def require_positive_int(value: Any, path: str, errors: list[str]) -> None:
    if not isinstance(value, int) or isinstance(value, bool) or value <= 0:
        errors.append(f"{path}: must be a positive integer")


def require_nonnegative_int(value: Any, path: str, errors: list[str]) -> None:
    if not isinstance(value, int) or isinstance(value, bool) or value < 0:
        errors.append(f"{path}: must be a non-negative integer")


def require_true(value: Any, path: str, errors: list[str]) -> None:
    if value is not True:
        errors.append(f"{path}: must be true")


def unique_objects_by_id(
    values: Any,
    path: str,
    errors: list[str],
) -> dict[str, dict[str, Any]]:
    if not isinstance(values, list):
        errors.append(f"{path}: must be an array")
        return {}
    result: dict[str, dict[str, Any]] = {}
    for index, value in enumerate(values):
        if not isinstance(value, dict):
            errors.append(f"{path}[{index}]: must be an object")
            continue
        case_id = value.get("id")
        if not isinstance(case_id, str) or not case_id:
            errors.append(f"{path}[{index}].id: must be non-empty text")
            continue
        if case_id in result:
            errors.append(f"{path}: duplicate id {case_id}")
            continue
        result[case_id] = value
    return result


def validate_matrix(matrix: dict[str, Any]) -> list[str]:
    errors: list[str] = []
    if matrix.get("schema") != MATRIX_SCHEMA:
        errors.append(f"schema: expected {MATRIX_SCHEMA}")
    require_text(matrix.get("name"), "name", errors)

    candidate = object_at(matrix, "candidate", errors)
    if candidate:
        require_text(candidate.get("package"), "candidate.package", errors)
        if candidate.get("version") != "2.0.1":
            errors.append("candidate.version: expected 2.0.1")
        require_text(
            candidate.get("packageSha256"),
            "candidate.packageSha256",
            errors,
        )
        require_text(
            candidate.get("sourcePrefsSha256"),
            "candidate.sourcePrefsSha256",
            errors,
        )
        require_text(
            candidate.get("rollbackPackageSha256"),
            "candidate.rollbackPackageSha256",
            errors,
        )

    probe = object_at(matrix, "writeProbe", errors)
    if probe:
        if probe.get("key") != "floatingKeyboardWindowCornerRadius":
            errors.append(
                "writeProbe.key: this batch is frozen to "
                "floatingKeyboardWindowCornerRadius"
            )
        if probe.get("before") != 30 or probe.get("written") != 31:
            errors.append(
                "writeProbe: frozen value transition must be 30 -> 31"
            )
        if probe.get("restored") != probe.get("before"):
            errors.append("writeProbe.restored: must equal writeProbe.before")

    order_cases = unique_objects_by_id(
        matrix.get("settingsOrderCases"),
        "settingsOrderCases",
        errors,
    )
    orders = {case.get("openingOrder") for case in order_cases.values()}
    if orders != {"original-to-replica", "replica-to-original"}:
        errors.append(
            "settingsOrderCases: require exactly one case in each opening order"
        )
    for case_id, case in order_cases.items():
        require_true(
            case.get("samePreferencesPidRequired"),
            f"settingsOrderCases.{case_id}.samePreferencesPidRequired",
            errors,
        )
        entries = case.get("entries")
        if not isinstance(entries, list) or len(entries) != 2:
            errors.append(
                f"settingsOrderCases.{case_id}.entries: require two entries"
            )
        root_order = tuple(
            entry.get("rootClass")
            for entry in entries or []
            if isinstance(entry, dict)
        )
        expected_root_order = EXPECTED_ROOT_ORDER.get(case.get("openingOrder"))
        if expected_root_order is not None and root_order != expected_root_order:
            errors.append(
                f"settingsOrderCases.{case_id}: root class order must be "
                f"{expected_root_order}"
            )

    page_cases = unique_objects_by_id(
        matrix.get("pageCases"),
        "pageCases",
        errors,
    )
    expected_pages = {
        "UI-ROOT",
        "UI-APPEARANCE",
        "UI-DYNAMIC-ISLAND",
        "UI-MENU",
        "UI-TRIGGER",
        "UI-SPLIT",
        "UI-ANIMATION",
        "UI-HARDWARE",
        "UI-NOTIFICATION-PERSISTENT",
    }
    if set(page_cases) != expected_pages:
        errors.append(
            "pageCases: require " + ", ".join(sorted(expected_pages))
        )
    for case_id, case in page_cases.items():
        require_text(
            case.get("entryPath"),
            f"pageCases.{case_id}.entryPath",
            errors,
        )
        require_true(
            case.get("visibleArtifactRequired"),
            f"pageCases.{case_id}.visibleArtifactRequired",
            errors,
        )

    f19_cases = unique_objects_by_id(
        matrix.get("f19Cases"),
        "f19Cases",
        errors,
    )
    actions = {case.get("action") for case in f19_cases.values()}
    if actions != set(F19_ACTIONS):
        errors.append(
            "f19Cases: require " + ", ".join(F19_ACTIONS)
        )
    for case_id, case in f19_cases.items():
        if "backupSnapshotsRequired" in case and not isinstance(case["backupSnapshotsRequired"], bool):
            errors.append(f"f19Cases.{case_id}.backupSnapshotsRequired: must be boolean")
        require_true(
            case.get("freshReaderRequired"),
            f"f19Cases.{case_id}.freshReaderRequired",
            errors,
        )
        require_true(
            case.get("originalDomainHashRequired"),
            f"f19Cases.{case_id}.originalDomainHashRequired",
            errors,
        )
        require_true(
            case.get("visibleArtifactRequired"),
            f"f19Cases.{case_id}.visibleArtifactRequired",
            errors,
        )

    coverage = object_at(matrix, "requiredCoverage", errors)
    for name in (
        "sourceRestored",
        "compiledIntoPackage",
        "hostLoaded",
        "visibleBehavior",
    ):
        require_true(coverage.get(name), f"requiredCoverage.{name}", errors)

    if ("requirePostRestoreDomainHashes" in matrix
            and not isinstance(matrix["requirePostRestoreDomainHashes"], bool)):
        errors.append("requirePostRestoreDomainHashes: must be boolean")
    policy = object_at(matrix, "runPolicy", errors)
    for name in (
        "oneDevice",
        "onePreferencesPidForBothOrders",
        "originalBaselineBeforeReplicaExclusive",
        "restoreBeforePass",
        "noBackgroundPreferenceEval",
    ):
        require_true(policy.get(name), f"runPolicy.{name}", errors)
    return errors


def validate_artifact(
    artifact: Any,
    path: str,
    package_sha256: str,
    expected_pid: int | None,
    errors: list[str],
) -> None:
    if not isinstance(artifact, dict):
        errors.append(f"{path}: missing UI artifact object")
        return
    if artifact.get("kind") not in {"screenshot", "video"}:
        errors.append(f"{path}.kind: must be screenshot or video")
    require_text(artifact.get("path"), f"{path}.path", errors)
    require_sha256(artifact.get("sha256"), f"{path}.sha256", errors)
    require_text(artifact.get("direction"), f"{path}.direction", errors)
    require_text(artifact.get("viewport"), f"{path}.viewport", errors)
    require_text(artifact.get("entryPath"), f"{path}.entryPath", errors)
    if artifact.get("packageSha256") != package_sha256:
        errors.append(f"{path}.packageSha256: must match tested DEB")
    require_positive_int(artifact.get("pid"), f"{path}.pid", errors)
    if expected_pid is not None and artifact.get("pid") != expected_pid:
        errors.append(f"{path}.pid: must match Preferences PID")


def validate_domain_hashes(
    value: Any,
    path: str,
    errors: list[str],
) -> dict[str, str]:
    domains = object_at({"domains": value}, "domains", errors)
    hashes: dict[str, str] = {}
    for domain_name in ("original", "replica"):
        domain = object_at({"domains": domains}, f"domains.{domain_name}", errors)
        for phase in ("before", "after"):
            require_sha256(
                domain.get(phase),
                f"{path}.{domain_name}.{phase}",
                errors,
            )
        if isinstance(domain.get("before"), str):
            hashes[f"{domain_name}.before"] = domain["before"]
        if isinstance(domain.get("after"), str):
            hashes[f"{domain_name}.after"] = domain["after"]
    return hashes


def validate_stage(
    stage_value: Any,
    path: str,
    result_package_sha256: str,
    errors: list[str],
) -> dict[str, Any]:
    if not isinstance(stage_value, dict):
        errors.append(f"{path}: must be an object")
        return {}
    stage = stage_value.get("stage")
    if stage not in STAGE_NAMES:
        errors.append(f"{path}.stage: invalid stage")
    if stage_value.get("packageSha256") != result_package_sha256:
        errors.append(f"{path}.packageSha256: must match tested replica DEB")
    require_sha256(stage_value.get("prefsSha256"), f"{path}.prefsSha256", errors)
    require_sha256(
        stage_value.get("activeOriginalPackageSha256"),
        f"{path}.activeOriginalPackageSha256",
        errors,
    )
    require_text(stage_value.get("evidenceDir"), f"{path}.evidenceDir", errors)
    if stage_value.get("safeMode") is not False:
        errors.append(f"{path}.safeMode: must be false")
    if stage_value.get("crashReports") != 0:
        errors.append(f"{path}.crashReports: must be 0")

    hosts = object_at(stage_value, "hosts", errors)
    pids: list[int] = []
    for host_name in HOST_NAMES:
        host = object_at(hosts, host_name, errors)
        host_path = f"{path}.hosts.{host_name}"
        require_positive_int(host.get("pid"), f"{host_path}.pid", errors)
        if isinstance(host.get("pid"), int):
            pids.append(host["pid"])
        for field in (
            "originalCount",
            "replicaCount",
            "helperOriginalCount",
            "helperReplicaCount",
        ):
            require_nonnegative_int(
                host.get(field),
                f"{host_path}.{field}",
                errors,
            )
        expected_replica = stage == "replica"
        original_count = host.get("originalCount")
        replica_count = host.get("replicaCount")
        if isinstance(original_count, int):
            if expected_replica and original_count != 0:
                errors.append(f"{host_path}.originalCount: expected 0")
            if not expected_replica and original_count <= 0:
                errors.append(f"{host_path}.originalCount: expected > 0")
        if isinstance(replica_count, int):
            if expected_replica and replica_count <= 0:
                errors.append(f"{host_path}.replicaCount: expected > 0")
            if not expected_replica and replica_count != 0:
                errors.append(f"{host_path}.replicaCount: expected 0")
        helper_original = host.get("helperOriginalCount")
        helper_replica = host.get("helperReplicaCount")
        if isinstance(helper_original, int):
            expected_helper = (
                1
                if stage != "replica" and host_name == "SpringBoard"
                else 0
            )
            if helper_original != expected_helper:
                errors.append(
                    f"{host_path}.helperOriginalCount: expected {expected_helper}"
                )
        if isinstance(helper_replica, int) and helper_replica != 0:
            errors.append(f"{host_path}.helperReplicaCount: expected 0")
    if len(pids) == 3 and len(set(pids)) != 3:
        errors.append(f"{path}.hosts: SpringBoard, Preferences and mediaserverd PIDs must be distinct")
    return stage_value


def validate_settings_orders(
    result: dict[str, Any],
    errors: list[str],
    require_post_restore: bool = False,
) -> None:
    package_sha = result.get("packageSha256")
    cases = result.get("settingsOrderCases")
    if not isinstance(cases, list) or len(cases) != 2:
        errors.append("settingsOrderCases: require exactly two cases")
        return
    pids: list[int] = []
    orders: set[str] = set()
    for index, case in enumerate(cases):
        path = f"settingsOrderCases[{index}]"
        if not isinstance(case, dict):
            errors.append(f"{path}: must be an object")
            continue
        order = case.get("openingOrder")
        if order not in OPENING_ORDERS:
            errors.append(f"{path}.openingOrder: invalid")
        else:
            orders.add(order)
        require_positive_int(case.get("prefsPid"), f"{path}.prefsPid", errors)
        if isinstance(case.get("prefsPid"), int):
            pids.append(case["prefsPid"])
        entries = case.get("entries")
        if not isinstance(entries, list) or len(entries) != 2:
            errors.append(f"{path}.entries: require two entries")
            continue
        root_order = []
        for entry_index, entry in enumerate(entries):
            entry_path = f"{path}.entries[{entry_index}]"
            if not isinstance(entry, dict):
                errors.append(f"{entry_path}: must be an object")
                continue
            require_text(entry.get("entryLabel"), f"{entry_path}.entryLabel", errors)
            root_order.append(entry.get("rootClass"))
            domain = entry.get("domain")
            if domain not in {"original", "replica"}:
                errors.append(f"{entry_path}.domain: invalid")
            # 入口类决定实际偏好域，不能随 domain 标签互换写入证据角色。
            expected_domain = {
                "TOJRootListController": "original",
                "TRPRootListController": "replica",
            }.get(entry.get("rootClass") if isinstance(entry.get("rootClass"), str) else "")
            if expected_domain is not None and domain != expected_domain:
                errors.append(f"{entry_path}.domain: must match rootClass ({expected_domain})")
            hashes = validate_domain_hashes(
                entry.get("domainHashes"),
                f"{entry_path}.domainHashes",
                errors,
            )
            other = "replica" if domain == "original" else "original"
            if domain in {"original", "replica"} and hashes:
                if hashes.get(f"{other}.before") != hashes.get(f"{other}.after"):
                    errors.append(
                        f"{entry_path}.domainHashes.{other}: must remain unchanged"
                    )
                if hashes.get(f"{domain}.before") == hashes.get(f"{domain}.after"):
                    errors.append(
                        f"{entry_path}.domainHashes.{domain}: write must change hash"
                    )
            # 独立恢复后读回证据必须对应本入口写前基线，角色不可互换。
            restore_path = f"{entry_path}.postRestoreDomainHashes"
            if "postRestoreDomainHashes" in entry:
                restored = entry["postRestoreDomainHashes"]
                if not isinstance(restored, dict):
                    errors.append(f"{restore_path}: must be an object")
                else:
                    for role in ("original", "replica"):
                        value = restored.get(role)
                        require_sha256(value, f"{restore_path}.{role}", errors)
                        baseline = hashes.get(f"{role}.before")
                        if baseline is not None and value != baseline:
                            errors.append(f"{restore_path}.{role}: must equal pre-write baseline")
            elif require_post_restore:
                errors.append(f"{restore_path}: required")
            probe = entry.get("writeProbe")
            if not isinstance(probe, dict):
                errors.append(f"{entry_path}.writeProbe: missing")
            else:
                if probe.get("key") != "floatingKeyboardWindowCornerRadius":
                    errors.append(f"{entry_path}.writeProbe.key: invalid probe")
                if probe.get("before") != 30 or probe.get("written") != 31:
                    errors.append(
                        f"{entry_path}.writeProbe: expected 30 -> 31"
                    )
                if probe.get("restored") != 30:
                    errors.append(f"{entry_path}.writeProbe.restored: expected 30")
            validate_artifact(
                entry.get("artifact"),
                f"{entry_path}.artifact",
                package_sha if isinstance(package_sha, str) else "",
                case.get("prefsPid") if isinstance(case.get("prefsPid"), int) else None,
                errors,
            )
        expected_roots = EXPECTED_ROOT_ORDER.get(order)
        if expected_roots is not None and tuple(root_order) != expected_roots:
            errors.append(f"{path}.entries: root class order mismatch")
    if orders != set(OPENING_ORDERS):
        errors.append("settingsOrderCases: both opening orders are required")
    if len(pids) == 2 and len(set(pids)) != 1:
        errors.append("settingsOrderCases: both orders must use the same Preferences PID")


def validate_pages(
    result: dict[str, Any],
    stages: dict[str, dict[str, Any]],
    errors: list[str],
) -> None:
    cases = result.get("pageCases")
    if not isinstance(cases, list):
        errors.append("pageCases: must be an array")
        return
    seen = set()
    for index, case in enumerate(cases):
        path = f"pageCases[{index}]"
        if not isinstance(case, dict):
            errors.append(f"{path}: must be an object")
            continue
        case_id = case.get("id")
        require_text(case_id, f"{path}.id", errors)
        if case_id in seen:
            errors.append(f"{path}.id: duplicate {case_id}")
        seen.add(case_id)
        require_text(case.get("entryPath"), f"{path}.entryPath", errors)
        for stage in STAGE_NAMES:
            stage_hosts = object_at(
                stages.get(stage, {}),
                "hosts",
                errors,
            )
            preferences = object_at(
                stage_hosts,
                "Preferences",
                errors,
            )
            expected_pid = (
                preferences.get("pid")
                if isinstance(preferences.get("pid"), int)
                else None
            )
            stage_artifact = case.get("stages")
            artifacts = object_at(
                {"stages": stage_artifact},
                f"stages.{stage}",
                errors,
            )
            artifact = artifacts.get("artifact") if artifacts else None
            if artifact is None:
                errors.append(f"{path}.stages.{stage}.artifact: missing")
            else:
                if not isinstance(artifact, dict):
                    errors.append(f"{path}.stages.{stage}.artifact: invalid")
                else:
                    require_text(
                        artifact.get("path"),
                        f"{path}.stages.{stage}.artifact.path",
                        errors,
                    )
                    require_sha256(
                        artifact.get("sha256"),
                        f"{path}.stages.{stage}.artifact.sha256",
                        errors,
                    )
                    require_text(
                        artifact.get("direction"),
                        f"{path}.stages.{stage}.artifact.direction",
                        errors,
                    )
                    if artifact.get("kind") not in {"screenshot", "video"}:
                        errors.append(
                            f"{path}.stages.{stage}.artifact.kind: invalid"
                        )
                    require_text(
                        artifact.get("viewport"),
                        f"{path}.stages.{stage}.artifact.viewport",
                        errors,
                    )
                    require_text(
                        artifact.get("entryPath"),
                        f"{path}.stages.{stage}.artifact.entryPath",
                        errors,
                    )
                    if artifact.get("packageSha256") != result.get("packageSha256"):
                        errors.append(
                            f"{path}.stages.{stage}.artifact.packageSha256: "
                            "must match tested DEB"
                        )
                    require_positive_int(
                        artifact.get("pid"),
                        f"{path}.stages.{stage}.artifact.pid",
                        errors,
                    )
                    if expected_pid is not None and artifact.get("pid") != expected_pid:
                        errors.append(
                            f"{path}.stages.{stage}.artifact.pid: "
                            "must match stage Preferences PID"
                        )
    expected_pages = {
        "UI-ROOT",
        "UI-APPEARANCE",
        "UI-DYNAMIC-ISLAND",
        "UI-MENU",
        "UI-TRIGGER",
        "UI-SPLIT",
        "UI-ANIMATION",
        "UI-HARDWARE",
        "UI-NOTIFICATION-PERSISTENT",
    }
    if seen != expected_pages:
        errors.append("pageCases: frozen UI coverage is incomplete")


def validate_f19(
    result: dict[str, Any],
    errors: list[str],
) -> None:
    cases = result.get("f19Cases")
    if not isinstance(cases, list):
        errors.append("f19Cases: must be an array")
        return
    actions = set()
    for index, case in enumerate(cases):
        path = f"f19Cases[{index}]"
        if not isinstance(case, dict):
            errors.append(f"{path}: must be an object")
            continue
        action = case.get("action")
        if action not in F19_ACTIONS:
            errors.append(f"{path}.action: invalid")
        else:
            actions.add(action)
        require_text(case.get("visibleResult"), f"{path}.visibleResult", errors)
        require_sha256(case.get("backupSha256"), f"{path}.backupSha256", errors)
        hashes = validate_domain_hashes(
            case.get("domainHashes"),
            f"{path}.domainHashes",
            errors,
        )
        if action in {"restore-cancel", "reset-cancel"} and hashes:
            for domain in ("original", "replica"):
                if hashes.get(f"{domain}.before") != hashes.get(f"{domain}.after"):
                    errors.append(f"{path}.domainHashes.{domain}: cancel changed data")
        if action in {"backup", "corrupt-backup", "empty-backup"} and hashes:
            for domain in ("original", "replica"):
                if hashes.get(f"{domain}.before") != hashes.get(f"{domain}.after"):
                    errors.append(
                        f"{path}.domainHashes.{domain}: must remain unchanged"
                    )
        if action in {"restore-valid", "reset-confirm"} and hashes:
            if hashes.get("original.before") != hashes.get("original.after"):
                errors.append(f"{path}.domainHashes.original: must remain unchanged")
            if hashes.get("replica.before") == hashes.get("replica.after"):
                errors.append(f"{path}.domainHashes.replica: operation did not change hash")
        if case.get("freshReaderObserved") is not True:
            errors.append(f"{path}.freshReaderObserved: must be true")
        require_true(case.get("rollbackVerified"), f"{path}.rollbackVerified", errors)
        validate_artifact(
            case.get("artifact"),
            f"{path}.artifact",
            result.get("packageSha256", ""),
            case.get("prefsPid")
            if isinstance(case.get("prefsPid"), int)
            else None,
            errors,
        )
        require_positive_int(case.get("prefsPid"), f"{path}.prefsPid", errors)
    if actions != set(F19_ACTIONS):
        errors.append("f19Cases: frozen F19 coverage is incomplete")


def validate_reset_cancel_snapshots(
    result: dict[str, Any], matrix: dict[str, Any] | None, errors: list[str]
) -> None:
    """核对取消还原前后的两份备份状态；不把整轮快照当作操作前值。"""
    planned = (matrix or {}).get("f19Cases", [])
    required = isinstance(planned, list) and any(
        isinstance(case, dict)
        and case.get("action") == "reset-cancel"
        and case.get("backupSnapshotsRequired") is True
        for case in planned
    )
    cases = result.get("f19Cases")
    if not isinstance(cases, list):
        return  # 基础 F19 校验负责报告类型错误。
    found = False
    for index, case in enumerate(cases):
        if not isinstance(case, dict) or case.get("action") != "reset-cancel":
            continue
        found = True
        if "backupSnapshots" not in case and not required:
            continue
        path = f"f19Cases[{index}].backupSnapshots"
        snapshots = object_at(case, "backupSnapshots", errors)
        values = {}
        for phase in ("before", "after"):
            snapshot = snapshots.get(phase)
            if not isinstance(snapshot, dict):
                errors.append(f"{path}.{phase}: required snapshot object")
                continue
            for domain in ("original", "replica"):
                value = snapshot.get(domain)
                if not isinstance(value, str) or not (
                    value == "ABSENT" or SHA256_RE.fullmatch(value)
                ):
                    errors.append(f"{path}.{phase}.{domain}: expected SHA-256 or ABSENT")
                else:
                    values[(phase, domain)] = value
        for domain in ("original", "replica"):
            if all((phase, domain) in values for phase in ("before", "after")):
                if values[("before", domain)] != values[("after", domain)]:
                    errors.append(f"{path}.{domain}: cancel changed backup")
    if required and not found:
        errors.append("f19Cases: required reset-cancel backup snapshots missing")


def validate_recovery(
    result: dict[str, Any],
    errors: list[str],
) -> None:
    recovery = object_at(result, "recovery", errors)
    if not recovery:
        return
    if recovery.get("status") != "PASS":
        errors.append("recovery.status: must be PASS")
    for name in (
        "originalRuntimeRestored",
        "replicaRuntimeAbsent",
        "preferencesDomainsRestored",
        "backupFileRestored",
        "choicyRestored",
        "noSafeMode",
        "noNewCrash",
    ):
        require_true(recovery.get(name), f"recovery.{name}", errors)
    for field in (
        "originalDomainSha256",
        "replicaDomainSha256",
        "backupSha256",
    ):
        require_sha256(recovery.get(field), f"recovery.{field}", errors)
    pre_test = object_at(result, "preTestSnapshot", errors)
    if pre_test:
        pairs = (
            ("originalDomainSha256", "originalDomainSha256"),
            ("replicaDomainSha256", "replicaDomainSha256"),
            ("backupSha256", "backupSha256"),
            ("choicySha256", "choicySha256"),
        )
        for recovery_field, pre_test_field in pairs:
            if recovery.get(recovery_field) != pre_test.get(pre_test_field):
                errors.append(
                    f"recovery.{recovery_field}: must equal "
                    f"preTestSnapshot.{pre_test_field}"
                )
    coverage = object_at(result, "coverage", errors)
    for name in (
        "sourceRestored",
        "compiledIntoPackage",
        "hostLoaded",
        "visibleBehavior",
    ):
        if not isinstance(coverage.get(name), bool):
            errors.append(f"coverage.{name}: must be boolean")


def validate_result(
    result: dict[str, Any], matrix: dict[str, Any] | None = None
) -> list[str]:
    errors: list[str] = []
    if result.get("schema") != RESULT_SCHEMA:
        errors.append(f"schema: expected {RESULT_SCHEMA}")
    require_text(result.get("runId"), "runId", errors)
    require_sha256(result.get("packageSha256"), "packageSha256", errors)
    require_sha256(result.get("prefsSha256"), "prefsSha256", errors)
    require_sha256(
        result.get("rollbackPackageSha256"),
        "rollbackPackageSha256",
        errors,
    )
    device = object_at(result, "device", errors)
    if device:
        require_text(
            device.get("connectionHost"),
            "device.connectionHost",
            errors,
        )
        require_sha256(device.get("udidHash"), "device.udidHash", errors)
        require_text(device.get("machine"), "device.machine", errors)
        require_text(device.get("ios"), "device.ios", errors)
        require_text(device.get("jailbreak"), "device.jailbreak", errors)
        require_text(
            device.get("bootSessionId"),
            "device.bootSessionId",
            errors,
        )
        require_text(device.get("operator"), "device.operator", errors)
    tools = object_at(result, "openDebug", errors)
    for field in (
        "reRunSha256",
        "threeLibraryVerifySha256",
        "packagePreflightSha256",
        "roundtripValidatorSha256",
    ):
        require_sha256(tools.get(field), f"openDebug.{field}", errors)

    raw_stages = result.get("stages")
    if not isinstance(raw_stages, list):
        errors.append("stages: must be an array")
        raw_stages = []
    stages: dict[str, dict[str, Any]] = {}
    for index, stage in enumerate(raw_stages):
        validated = validate_stage(
            stage,
            f"stages[{index}]",
            result.get("packageSha256", ""),
            errors,
        )
        if isinstance(stage, dict) and isinstance(stage.get("stage"), str):
            stage_name = stage["stage"]
            if stage_name in stages:
                errors.append(f"stages: duplicate stage {stage_name}")
            stages[stage_name] = validated
    if set(stages) != set(STAGE_NAMES):
        errors.append("stages: require original, replica and restored exactly once")

    validate_settings_orders(
        result, errors, (matrix or {}).get("requirePostRestoreDomainHashes") is True
    )
    validate_pages(result, stages, errors)
    validate_f19(result, errors)
    validate_reset_cancel_snapshots(result, matrix, errors)
    validate_recovery(result, errors)
    return errors


def artifact_template(entry_path: str, pid: Any = None) -> dict[str, Any]:
    return {
        "kind": "screenshot",
        "path": "REPLACE_WITH_UI_ARTIFACT_PATH",
        "sha256": "REPLACE_WITH_64_LOWERCASE_HEX",
        "direction": "portrait",
        "viewport": "REPLACE_WITH_POINTS_AND_SCALE",
        "entryPath": entry_path,
        "packageSha256": "REPLACE_WITH_TESTED_DEB_SHA256",
        "pid": pid,
    }


def result_template(matrix: dict[str, Any]) -> dict[str, Any]:
    stages = []
    for index, stage_name in enumerate(STAGE_NAMES):
        stages.append(
            {
                "stage": stage_name,
                "packageSha256": "REPLACE_WITH_TESTED_DEB_SHA256",
                "prefsSha256": f"REPLACE_WITH_{stage_name.upper()}_PREFS_SHA256",
                "activeOriginalPackageSha256": (
                    "REPLACE_WITH_INSTALLED_ORIGINAL_PACKAGE_SHA256"
                ),
                "evidenceDir": f"evidence/device/runs/REPLACE/{stage_name}",
                "safeMode": False,
                "crashReports": 0,
                "hosts": {
                    host_name: {
                        "pid": (
                            f"REPLACE_WITH_{stage_name.upper()}_"
                            f"{host_name.upper()}_PID"
                        ),
                        "originalCount": None,
                        "replicaCount": None,
                        "helperOriginalCount": None,
                        "helperReplicaCount": None,
                    }
                    for host_name in HOST_NAMES
                },
            }
        )

    settings_orders = []
    for case in matrix.get("settingsOrderCases", []):
        if not isinstance(case, dict):
            continue
        entries = []
        for entry in case.get("entries", []):
            if not isinstance(entry, dict):
                continue
            entries.append(
                {
                    "entryLabel": entry.get("entryLabel"),
                    "rootClass": entry.get("rootClass"),
                    "domain": entry.get("domain"),
                    "domainHashes": {
                        domain: {
                            "before": "REPLACE_WITH_64_LOWERCASE_HEX",
                            "after": "REPLACE_WITH_64_LOWERCASE_HEX",
                        }
                        for domain in ("original", "replica")
                    },
                    "writeProbe": {
                        "key": "floatingKeyboardWindowCornerRadius",
                        "before": 30,
                        "written": 31,
                        "restored": 30,
                    },
                    "artifact": artifact_template(
                        "REPLACE_WITH_ENTRY_PATH"
                    ),
                }
            )
        settings_orders.append(
            {
                "openingOrder": case.get("openingOrder"),
                "prefsPid": "REPLACE_WITH_REPLICA_PREFERENCES_PID",
                "entries": entries,
            }
        )

    page_cases = []
    for case in matrix.get("pageCases", []):
        if not isinstance(case, dict):
            continue
        entry_path = str(case.get("entryPath", "REPLACE_WITH_ENTRY_PATH"))
        page_cases.append(
            {
                "id": case.get("id"),
                "entryPath": entry_path,
                "stages": {
                    stage_name: {
                        "artifact": artifact_template(
                            entry_path,
                            (
                                f"REPLACE_WITH_{stage_name.upper()}_"
                                "PREFERENCES_PID"
                            ),
                        )
                    }
                    for stage_name in STAGE_NAMES
                },
            }
        )

    f19_cases = []
    for case in matrix.get("f19Cases", []):
        if not isinstance(case, dict):
            continue
        f19_cases.append(
            {
                "action": case.get("action"),
                "prefsPid": "REPLACE_WITH_REPLICA_PREFERENCES_PID",
                "visibleResult": "REPLACE_WITH_VISIBLE_RESULT",
                "backupSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
                "domainHashes": {
                    domain: {
                        "before": "REPLACE_WITH_64_LOWERCASE_HEX",
                        "after": "REPLACE_WITH_64_LOWERCASE_HEX",
                    }
                    for domain in ("original", "replica")
                },
                "freshReaderObserved": True,
                "rollbackVerified": True,
                "artifact": artifact_template(
                    "Settings > Plugins > TrollOpen 复刻",
                    "REPLACE_WITH_REPLICA_PREFERENCES_PID",
                ),
            }
        )

        if case.get("action") == "reset-cancel" and case.get("backupSnapshotsRequired") is True:
            f19_cases[-1]["backupSnapshots"] = {
                phase: {domain: "UNKNOWN" for domain in ("original", "replica")}
                for phase in ("before", "after")
            }

    return {
        "schema": RESULT_SCHEMA,
        "runId": "REPLACE_WITH_UTC_TIMESTAMP_AND_DEVICE_ALIAS",
        "packageSha256": "REPLACE_WITH_TESTED_DEB_SHA256",
        "prefsSha256": "REPLACE_WITH_SOURCE_BUILD_PREFS_SHA256",
        "rollbackPackageSha256": matrix.get("candidate", {}).get(
            "rollbackPackageSha256",
            "REPLACE_WITH_ROLLBACK_DEB_SHA256",
        ),
        "device": {
            "connectionHost": "REPLACE_WITH_DEVICE_HOST",
            "udidHash": "REPLACE_WITH_64_LOWERCASE_HEX",
            "machine": "REPLACE_WITH_MACHINE",
            "ios": "REPLACE_WITH_IOS_VERSION",
            "jailbreak": "roothide",
            "bootSessionId": "REPLACE_WITH_BOOT_SESSION",
            "operator": "REPLACE_WITH_SINGLE_OPERATOR_NAME"
        },
        "openDebug": {
            "reRunSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "threeLibraryVerifySha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "packagePreflightSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "roundtripValidatorSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
        },
        "stages": stages,
        "settingsOrderCases": settings_orders,
        "pageCases": page_cases,
        "f19Cases": f19_cases,
        "preTestSnapshot": {
            "originalDomainSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "replicaDomainSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "backupSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "choicySha256": "REPLACE_WITH_64_LOWERCASE_HEX",
        },
        "recovery": {
            "status": "REPLACE_WITH_PASS",
            "originalRuntimeRestored": False,
            "replicaRuntimeAbsent": False,
            "preferencesDomainsRestored": False,
            "backupFileRestored": False,
            "choicyRestored": False,
            "noSafeMode": False,
            "noNewCrash": False,
            "originalDomainSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "replicaDomainSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "backupSha256": "REPLACE_WITH_64_LOWERCASE_HEX",
            "choicySha256": "REPLACE_WITH_64_LOWERCASE_HEX",
        },
        "coverage": {
            "sourceRestored": False,
            "compiledIntoPackage": False,
            "hostLoaded": False,
            "visibleBehavior": False,
        },
    }


def _read_backup(path: Path) -> tuple[dict[str, Any], int, dict | None, bytes | None]:
    """从一次读取的字节生成不含备份键值的主机观察。"""
    try:
        # 跟随有效链接；先排除特殊文件，避免打开设备等非普通对象。
        if not stat.S_ISREG(path.stat().st_mode):
            return {"state": "UNREADABLE", "size": None, "sha256": None}, 1, None, None
        # 非阻塞打开防止检查后路径被替换成 FIFO；再核对实际打开的对象。
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                return {"state": "UNREADABLE", "size": None, "sha256": None}, 1, None, None
            with os.fdopen(fd, "rb", closefd=False) as stream:
                data = stream.read()
        finally:
            os.close(fd)
    except FileNotFoundError:
        # 读取会跟随链接；只有目录项也不存在时才报告 ABSENT。
        try:
            path.lstat()
        except FileNotFoundError:
            return {"state": "ABSENT", "size": None, "sha256": None}, 0, None, None
        except OSError:
            pass
        return {"state": "UNREADABLE", "size": None, "sha256": None}, 1, None, None
    except OSError:
        return {"state": "UNREADABLE", "size": None, "sha256": None}, 1, None, None
    observation = {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
    dictionary = None
    if not data:
        state = "EMPTY_FILE"
    else:
        try:
            value = plistlib.loads(data)
        except (plistlib.InvalidFileException, ValueError, TypeError,
                OverflowError, ExpatError, AttributeError, RecursionError):
            state = "INVALID_PLIST"
        else:
            if isinstance(value, dict):
                dictionary = value
                state = "DICTIONARY" if value else "EMPTY_DICTIONARY"
            else:
                state = "NON_DICTIONARY"
    return {"state": state, **observation}, 0, dictionary, data


def inspect_backup(path: Path) -> tuple[dict[str, Any], int]:
    observation, status, _, _ = _read_backup(path)
    return observation, status


def _typed_equal(left: Any, right: Any) -> bool:
    """递归保留 plist 类型，避免 True、1 与 1.0 被判为相同。"""
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(
            _typed_equal(left[key], right[key]) for key in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(
            _typed_equal(a, b) for a, b in zip(left, right))
    if isinstance(left, float) and left == 0.0 and right == 0.0:
        # 键盘偏移保留浮点零的符号，不能把丢失负零的回滚判为等值。
        return math.copysign(1.0, left) == math.copysign(1.0, right)
    return left == right


def compare_backup(backup: Path, current: Path) -> tuple[dict[str, Any], int]:
    """两侧分别走安全读取路径，只公开状态、大小与原始字节摘要。"""
    before, _, left, left_bytes = _read_backup(backup)
    after, _, right, right_bytes = _read_backup(current)
    file_bytes_equal = (left_bytes == right_bytes
                        if left_bytes is not None and right_bytes is not None else None)
    comparable = left is not None and right is not None
    try:
        equal = left is not None and right is not None and _typed_equal(left, right)
    except RecursionError:
        # 解析成功也可能超过比较递归预算；不能把部分比较当作一致。
        equal = False
        comparable = False
    # F19 延迟写盘须分开判断原始字节与类型敏感字典；不推断差异成因。
    if not comparable:
        classification = "UNCOMPARABLE"
    elif not equal:
        classification = "SEMANTIC_DIFFERENCE"
    elif file_bytes_equal:
        classification = "IDENTICAL"
    else:
        classification = "SERIALIZATION_ONLY"
    return {"backup": before, "current": after, "equal": equal,
            "fileBytesEqual": file_bytes_equal,
            "classification": classification}, int(not equal)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--compare-backup", type=Path, nargs=2,
                       metavar=("BACKUP", "CURRENT"),
                       help="compare local plist dictionaries without disclosing content")
    modes.add_argument("--inspect-backup", type=Path,
                        help="inspect one local plist without disclosing its keys or values")
    parser.add_argument("--matrix", type=Path)
    parser.add_argument("--result", type=Path)
    parser.add_argument(
        "--write-template",
        type=Path,
        help="write a complete result scaffold from the matrix",
    )
    parser.add_argument("--out", type=Path)
    args = parser.parse_args(argv)
    if args.inspect_backup is not None or args.compare_backup is not None:
        if any(getattr(args, name) is not None for name in ("matrix", "result", "write_template", "out")):
            parser.error("backup modes cannot be combined with validation options")
    elif args.matrix is None:
        parser.error("the following arguments are required: --matrix")
    return args


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if args.compare_backup is not None:
        observation, exit_code = compare_backup(*args.compare_backup)
        print(json.dumps(observation, sort_keys=True))
        return exit_code
    if args.inspect_backup is not None:
        observation, exit_code = inspect_backup(args.inspect_backup)
        print(json.dumps(observation, sort_keys=True))
        return exit_code
    errors: list[str] = []
    try:
        matrix = load_object(args.matrix)
        errors.extend(validate_matrix(matrix))
        if args.write_template and not errors:
            args.write_template.parent.mkdir(parents=True, exist_ok=True)
            args.write_template.write_text(
                json.dumps(
                    result_template(matrix),
                    ensure_ascii=False,
                    indent=2,
                    sort_keys=False,
                )
                + "\n",
                encoding="utf-8",
            )
        if args.result:
            result = load_object(args.result)
            errors.extend(validate_result(result, matrix))
            candidate = matrix.get("candidate", {})
            expected_package_sha = candidate.get("packageSha256")
            if (
                isinstance(expected_package_sha, str)
                and SHA256_RE.fullmatch(expected_package_sha)
                and result.get("packageSha256") != expected_package_sha
            ):
                errors.append(
                    "result.packageSha256: does not match frozen matrix DEB"
                )
            expected_prefs_sha = candidate.get("sourcePrefsSha256")
            if (
                isinstance(expected_prefs_sha, str)
                and SHA256_RE.fullmatch(expected_prefs_sha)
                and result.get("prefsSha256") != expected_prefs_sha
            ):
                errors.append(
                    "result.prefsSha256: does not match frozen matrix Prefs"
                )
    except (OSError, ValueError, json.JSONDecodeError) as error:
        errors.append(str(error))

    report = {
        "schema": REPORT_SCHEMA,
        "matrix": str(args.matrix.resolve()),
        "result": str(args.result.resolve()) if args.result else None,
        "status": "pass" if not errors else "fail",
        "errors": errors,
    }
    rendered = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(rendered, encoding="utf-8")
    print(json.dumps({"status": report["status"], "errors": len(errors)}))
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())

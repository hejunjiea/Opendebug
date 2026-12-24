#!/usr/bin/env python3
"""离线核对 F01 原版与候选的两份应用自身诊断声明。

每份 JSON 带 schema、source、role、runID、deviceID、bootSessionID、
PreferencesPID。imageSample 重复这五个身份字段，并给出 complete 和 images。
每个映像提供 path，本回合 Prefs 另带 loadedPrefsSha256、runtimeImageSha256。
结果只反映两份输入的一致性。采样来源、摘要计算、清单完整性和可见行为另行验证。
"""

import argparse
import json
from pathlib import Path, PurePosixPath

from odebug_settings_roundtrip_validate import load_object, require_positive_int, require_sha256

SCHEMA = "odebug-settings-image-identity-v1"
BINDINGS = ("runID", "role", "deviceID", "bootSessionID", "PreferencesPID")


def image_path(value):
    """使用设备绝对路径比较，统一 iOS 上 /private/var 的常见写法。"""
    if not isinstance(value, str) or not value.startswith("/") or value.startswith("//"):
        raise ValueError("expected an absolute image path")
    path = PurePosixPath(value)
    if ".." in path.parts or str(path) != value or not path.name:
        raise ValueError("expected a canonical image path")
    return value.removeprefix("/private") if value.startswith("/private/var/") else value


def check_round(report, role, own_path, other_path, errors):
    if report.get("schema") != SCHEMA or report.get("role") != role:
        errors.append(f"{role}: unexpected schema or role")
    if report.get("source") != "application-self-diagnostic":
        errors.append(f"{role}: application self-diagnostic receipt required")
    for key in ("runID", "deviceID", "bootSessionID"):
        value = report.get(key)
        if not isinstance(value, str) or value.strip().upper() in ("", "UNKNOWN"):
            errors.append(f"{role}: missing {key}")
    require_positive_int(report.get("PreferencesPID"), f"{role}.PreferencesPID", errors)
    sample = report.get("imageSample")
    if not isinstance(sample, dict) or sample.get("complete") is not True:
        errors.append(f"{role}: complete image sample required")
        return
    for key in BINDINGS:
        if key not in sample or type(sample[key]) is not type(report.get(key)) or sample[key] != report.get(key):
            errors.append(f"{role}: image sample does not match {key}")
    images = sample.get("images")
    if not isinstance(images, list):
        errors.append(f"{role}: missing image list")
        return
    seen = set()
    for image in images:
        try:
            path = image_path(image.get("path") if isinstance(image, dict) else None)
        except ValueError:
            errors.append(f"{role}: invalid image path")
            continue
        if path in seen:
            errors.append(f"{role}: duplicate image {path}")
        seen.add(path)
        if path == own_path:
            for key in ("runtimeImageSha256", "loadedPrefsSha256"):
                require_sha256(image.get(key), f"{role}.{key}", errors)
    if own_path not in seen:
        errors.append(f"{role}: expected Prefs missing")
    if other_path in seen:
        errors.append(f"{role}: other Prefs present")


def validate(original, candidate, original_path, candidate_path):
    errors = []
    original_path, candidate_path = image_path(original_path), image_path(candidate_path)
    if original_path == candidate_path:
        errors.append("expected Prefs paths must be distinct")
    check_round(original, "original", original_path, candidate_path, errors)
    check_round(candidate, "candidate", candidate_path, original_path, errors)
    if original.get("runID") == candidate.get("runID"):
        errors.append("duplicate runID")
    for key in ("deviceID", "bootSessionID"):
        if original.get(key) != candidate.get(key):
            errors.append(f"rounds differ on {key}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--original-prefs", required=True)
    parser.add_argument("--candidate-prefs", required=True)
    args = parser.parse_args()
    try:
        errors = validate(load_object(args.original), load_object(args.candidate),
                          args.original_prefs, args.candidate_prefs)
    except (OSError, ValueError) as exc:
        errors = [str(exc)]
    print(json.dumps({"receiptConsistency": "rejected" if errors else "consistent",
                      "scope": "offline-declarations-only", "errors": errors}, ensure_ascii=False))
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(main())

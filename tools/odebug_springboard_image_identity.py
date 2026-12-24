#!/usr/bin/env python3
"""Check three authenticated SpringBoard receipts against independent expectations."""

import argparse
import json
import math
from pathlib import Path, PurePosixPath
import re
from uuid import UUID

SCHEMA = "odebug-springboard-image-identity-v1"
HASH_SCOPE = "mapped-mach-o-text-filesize-v1"
BINDING = ("role", "runID", "deviceID", "bootSessionID", "SpringBoardPID")
IDENTITY = ("path", "uuid", "loadedFileSha256", "runtimeImageSha256")
MODULES = {
    "original": (
        "TrollOpenJB.dylib", "TrollOpenKeyboard.dylib", "TrollOpenCamera.dylib",
        "AATrollOpenUnlock.dylib",
    ),
    "candidate": (
        "TrollOpenJBReplica.dylib", "TrollOpenKeyboardReplica.dylib", "TrollOpenCameraReplica.dylib",
    ),
}


def valid_uuid(value):
    if not isinstance(value, str):
        return False
    try:
        return str(UUID(value)) == value.lower()
    except ValueError:
        return False


def valid_digest(value):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None


def validate_round(receipts, expected):
    role = expected.get("role")
    if not isinstance(role, str) or role not in MODULES:
        return ["invalid expected role"]
    pid = expected.get("SpringBoardPID")
    if type(pid) is not int or pid <= 0 or not valid_uuid(expected.get("bootSessionID")):
        return ["invalid expected PID or boot session"]
    if not all(isinstance(expected.get(k), str) and expected[k] for k in ("deviceID", "runID")):
        return ["missing expected device or run ID"]
    path = expected.get("path")
    main_name = MODULES[role][0]
    if not isinstance(path, str) or not path.startswith("/") or PurePosixPath(path).name != main_name:
        return ["invalid expected main image path"]
    if not valid_uuid(expected.get("uuid")) or not all(valid_digest(expected.get(k)) for k in IDENTITY[2:]):
        return ["invalid expected Mach-O identity"]
    if len(receipts) != 3:
        return ["expected before, held and released receipts"]

    errors = []
    last_uptime = -1
    opposite = set(MODULES["original" if role == "candidate" else "candidate"])
    for phase, receipt in zip(("before", "held", "released"), receipts, strict=True):
        sample = receipt.get("imageSample") if isinstance(receipt, dict) else None
        if not isinstance(sample, dict) or receipt.get("schema") != SCHEMA or receipt.get("source") != "application-self-diagnostic":
            errors.append(f"{phase}: missing or invalid receipt")
            continue
        if any(receipt.get(k) != expected[k] or sample.get(k) != expected[k] for k in BINDING):
            errors.append(f"{phase}: round, host or role binding mismatch")
        if type(receipt.get("SpringBoardPID")) is not int or type(sample.get("SpringBoardPID")) is not int:
            errors.append(f"{phase}: invalid PID type")

        uptime = sample.get("sampledAtUptime")
        if type(uptime) not in (int, float) or not math.isfinite(uptime) or uptime < 0 or uptime <= last_uptime:
            errors.append(f"{phase}: timestamps must be finite and strictly increasing")
        else:
            last_uptime = uptime

        images = sample.get("images")
        count = sample.get("imageCount")
        if (sample.get("complete") is not True or sample.get("runtimeHashScope") != HASH_SCOPE
                or not isinstance(images, list) or type(count) is not int or count <= 0 or count != len(images)):
            errors.append(f"{phase}: incomplete inventory or unexpected hash scope")
            continue
        paths = [image.get("path") if isinstance(image, dict) else None for image in images]
        if any(not isinstance(p, str) or not p.startswith("/") for p in paths) or len(set(paths)) != count:
            errors.append(f"{phase}: invalid or duplicated image paths")
            continue
        if opposite.intersection(PurePosixPath(p).name for p in paths):
            errors.append(f"{phase}: opposite-role module loaded")
        targets = [image for image in images if PurePosixPath(image["path"]).name == main_name]
        if len(targets) != 1:
            errors.append(f"{phase}: expected exactly one main image")
        elif any(targets[0].get(k) != expected[k] for k in IDENTITY):
            errors.append(f"{phase}: mapped or installed image identity differs from expected")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("held", type=Path)
    parser.add_argument("released", type=Path)
    parser.add_argument("--expected", type=Path, required=True, help="JSON of independently known binding and identity")
    args = parser.parse_args()
    try:
        expected = json.loads(args.expected.read_bytes())
        if not isinstance(expected, dict):
            raise ValueError("expected JSON object")
        receipts = [json.loads(p.read_bytes()) for p in (args.before, args.held, args.released)]
        errors = validate_round(receipts, expected)
    except (OSError, ValueError) as error:
        errors = [str(error)]
    print(json.dumps({"receiptConsistency": "rejected" if errors else "consistent",
                      "scope": "offline-receipts-only", "errors": errors}, ensure_ascii=False))
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())

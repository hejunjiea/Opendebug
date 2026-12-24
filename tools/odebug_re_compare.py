#!/usr/bin/env python3
"""Compare two ODebug !re evidence JSON files without hiding uncertain results."""

from __future__ import annotations

import argparse
import difflib
import math
from datetime import datetime, timezone
import json
import re
import sys
from pathlib import Path
from typing import Any


ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
ISO_DATE_RE = re.compile(r"\b\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z\b")
UUID_RE = re.compile(
    r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-"
    r"[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b"
)
HEX_ADDRESS_RE = re.compile(r"\b0x[0-9A-Fa-f]{4,}\b")
ADDRESS_FIELD_RE = re.compile(
    r"(?i)\b(object|objectValue|implementation|target|view|address|"
    r"owner|trampoline|class_ptr|isa)\s*="
)
MODULE_ADDRESS_RE = re.compile(r"^\s*\d+\s+0x[0-9A-Fa-f]+(?:\s|$)")
FIELD_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_.-]*)\s*=\s*(.*)$")
FIELD_TOKEN_RE = re.compile(
    r"([A-Za-z_][A-Za-z0-9_.-]*)\s*=\s*(.*?)(?=\s+[A-Za-z_][A-Za-z0-9_.-]*\s*=|$)"
)


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise ValueError(f"file not found: {path}") from None
    except json.JSONDecodeError as error:
        raise ValueError(f"invalid JSON in {path}: {error}") from error


def normalize_text(value: str, ignored_fields: set[str]) -> str:
    text = ANSI_RE.sub("", value or "")
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = ISO_DATE_RE.sub("<timestamp>", text)
    text = re.sub(r"\bBootSessionID(?:\s*:\s*|\s+)[0-9A-Fa-f-]{8,}", "BootSessionID: <boot-session>", text)
    text = UUID_RE.sub("<uuid>", text)
    text = re.sub(r"\bpid(?:=|:\s*|\s+)\d+", "pid=<pid>", text, flags=re.IGNORECASE)
    text = re.sub(r"\bstarted=\d+", "started=<timestamp>", text)
    text = re.sub(r"\bfd=\d+", "fd=<fd>", text)
    text = re.sub(r"\bslide=[+-]?\d+", "slide=<slide>", text)
    text = re.sub(
        r"(?i)\b(object|objectValue|implementation|target)=0x[0-9A-Fa-f]+",
        r"\1=<address>",
        text,
    )

    normalized_lines: list[str] = []
    for line in text.splitlines():
        key = ""
        match = FIELD_RE.match(line.strip())
        if match:
            key = match.group(1)
        # Only normalize known pointer/address positions. Unconditionally
        # replacing every 0x value turned reason/level/state/mask changes into
        # false matches and could promote unequal runtime behavior to PASS.
        command_address = line.lstrip().startswith("!re ") and "0x" in line
        if (ADDRESS_FIELD_RE.search(line) or MODULE_ADDRESS_RE.match(line) or
                command_address):
            line = HEX_ADDRESS_RE.sub("<address>", line)
        normalized_lines.append(line.rstrip())
    return "\n".join(normalized_lines).strip()


def command_matches(command: str, required: str) -> bool:
    command = re.sub(r"\s+", " ", command.strip())
    required = re.sub(r"\s+", " ", required.strip())
    return command == required or command.startswith(required + " ")


def evidence_records(document: dict[str, Any], ignored_fields: set[str]) -> list[dict[str, Any]]:
    raw_records = document.get("records")
    if not isinstance(raw_records, list):
        raise ValueError("evidence document has no records array")
    records: list[dict[str, Any]] = []
    for item in raw_records:
        if not isinstance(item, dict):
            continue
        command = normalize_text(str(item.get("command", "")), ignored_fields)
        output = normalize_text(str(item.get("output", "")), ignored_fields)
        fields: dict[str, str] = {}
        for line in output.splitlines():
            for match in FIELD_TOKEN_RE.finditer(line.strip()):
                if match.group(1).lower() not in ignored_fields:
                    fields[match.group(1)] = match.group(2).strip()
        records.append(
            {
                "command": command,
                "output": output,
                "fields": fields,
                "truncated": bool(item.get("truncated", False)),
            }
        )
    return records


def compare_inputs(
    original: dict[str, Any],
    replica: dict[str, Any],
    required_inputs: list[str],
    ignored_inputs: set[str],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    differences: list[dict[str, Any]] = []
    pending: list[dict[str, Any]] = []
    original_inputs = original.get("inputs", {})
    replica_inputs = replica.get("inputs", {})
    if not isinstance(original_inputs, dict):
        original_inputs = {}
    if not isinstance(replica_inputs, dict):
        replica_inputs = {}

    def has_required_value(inputs: dict[str, Any], key: str) -> bool:
        value = inputs.get(key)
        return key in inputs and value is not None and not (
            isinstance(value, str) and value.strip().upper() in {"", "UNKNOWN"}
        )

    for key in required_inputs:
        original_present = has_required_value(original_inputs, key)
        replica_present = has_required_value(replica_inputs, key)
        if not original_present or not replica_present:
            pending.append(
                {
                    "kind": "required-input-missing",
                    "input": key,
                    "original": original_present,
                    "replica": replica_present,
                }
            )

    # Required-input usable presence is checked above even when a field is excluded
    # from value comparison (for example, runId differs by design per run).
    all_keys = sorted((set(original_inputs) | set(replica_inputs)) - ignored_inputs)
    for key in all_keys:
        original_value = original_inputs.get(key)
        replica_value = replica_inputs.get(key)
        if original_value != replica_value:
            differences.append(
                {
                    "kind": "input-value",
                    "input": key,
                    "original": original_value,
                    "replica": replica_value,
                }
            )
    return differences, pending


def compare_records(
    original_records: list[dict[str, Any]],
    replica_records: list[dict[str, Any]],
    required_commands: list[str],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    differences: list[dict[str, Any]] = []
    pending: list[dict[str, Any]] = []

    for required in required_commands:
        in_original = any(command_matches(record["command"], required) for record in original_records)
        in_replica = any(command_matches(record["command"], required) for record in replica_records)
        if not in_original or not in_replica:
            pending.append(
                {
                    "kind": "required-command-missing",
                    "command": required,
                    "original": in_original,
                    "replica": in_replica,
                }
            )

    maximum = max(len(original_records), len(replica_records))
    for index in range(maximum):
        original = original_records[index] if index < len(original_records) else None
        replica = replica_records[index] if index < len(replica_records) else None
        if original is None or replica is None:
            pending.append(
                {
                    "kind": "record-count-mismatch",
                    "record": index,
                    "originalRecords": len(original_records),
                    "replicaRecords": len(replica_records),
                }
            )
            break

        if original["command"] != replica["command"]:
            differences.append(
                {
                    "kind": "command-order",
                    "record": index,
                    "original": original["command"],
                    "replica": replica["command"],
                }
            )
            continue

        for field in sorted(set(original["fields"]) | set(replica["fields"])):
            original_value = original["fields"].get(field)
            replica_value = replica["fields"].get(field)
            if original_value != replica_value:
                differences.append(
                    {
                        "kind": "field-value",
                        "record": index,
                        "command": original["command"],
                        "field": field,
                        "original": original_value,
                        "replica": replica_value,
                    }
                )

        if original["output"] != replica["output"]:
            original_lines = original["output"].splitlines()
            replica_lines = replica["output"].splitlines()
            diff = list(
                difflib.unified_diff(
                    original_lines,
                    replica_lines,
                    fromfile=f"original:{index}:{original['command']}",
                    tofile=f"replica:{index}:{replica['command']}",
                    lineterm="",
                )
            )
            differences.append(
                {
                    "kind": "normalized-output",
                    "record": index,
                    "command": original["command"],
                    "diff": diff,
                }
            )

        if original["truncated"] or replica["truncated"]:
            pending.append(
                {
                    "kind": "truncated-evidence",
                    "record": index,
                    "command": original["command"],
                    "original": original["truncated"],
                    "replica": replica["truncated"],
                }
            )
    return differences, pending


def compare_documents(
    original: dict[str, Any],
    replica: dict[str, Any],
    scenario: dict[str, Any] | None = None,
) -> dict[str, Any]:
    scenario = scenario or {}
    ignored_fields = {
        str(value).lower()
        for value in scenario.get(
            "ignored_fields",
            ["pid", "object", "objectValue", "implementation", "slide", "address"],
        )
    }
    required_inputs = [str(value) for value in scenario.get("required_inputs", [])]
    ignored_inputs_value = scenario.get("ignored_inputs", [])
    if not isinstance(ignored_inputs_value, list) or any(
        not isinstance(value, str) for value in ignored_inputs_value
    ):
        raise ValueError("scenario.ignored_inputs must be an array of strings")
    ignored_inputs = set(ignored_inputs_value)
    required_commands = [str(value) for value in scenario.get("required_commands", [])]

    metadata_differences: list[dict[str, Any]] = []
    pending: list[dict[str, Any]] = []
    for field in ("format", "name", "process", "bundleIdentifier"):
        original_value = original.get(field)
        replica_value = replica.get(field)
        if original_value != replica_value:
            metadata_differences.append(
                {
                    "kind": "metadata",
                    "field": field,
                    "original": original_value,
                    "replica": replica_value,
                }
            )

    input_differences, input_pending = compare_inputs(
        original, replica, required_inputs, ignored_inputs
    )
    original_records = evidence_records(original, ignored_fields)
    replica_records = evidence_records(replica, ignored_fields)
    record_differences, record_pending = compare_records(
        original_records, replica_records, required_commands
    )

    differences = metadata_differences + input_differences + record_differences
    pending.extend(input_pending)
    pending.extend(record_pending)
    status = "different" if differences else ("pending" if pending else "match")
    return {
        "status": status,
        "scenario": scenario.get("name"),
        "summary": {
            "differences": len(differences),
            "pending": len(pending),
            "originalRecords": len(original_records),
            "replicaRecords": len(replica_records),
        },
        "differences": differences,
        "pending": pending,
    }


def _incident_times(record: dict[str, Any]) -> dict[str, Any]:
    """仅导出时间和大小。文件属主及观察日志中的进程都不能证明写入者。"""
    result = {"writer": None, "sizeBytes": None, "mtimeUTC": None,
              "detectedUTC": None, "detectionDeltaSeconds": None}
    try:
        size, mtime, *_ = record["stat"].split()
        stamp = datetime.fromtimestamp(int(mtime), timezone.utc)
        if int(size) < 0:
            return result
        result.update(sizeBytes=int(size), mtimeUTC=stamp.isoformat())
        date, clock, zone, _ = record["watchdog"].split(maxsplit=3)
        observed = datetime.strptime(f"{date} {clock} {zone}", "%Y-%m-%d %H:%M:%S %z")
        result.update(detectedUTC=observed.astimezone(timezone.utc).isoformat(),
                      detectionDeltaSeconds=(observed - stamp).total_seconds())
    except (AttributeError, KeyError, ValueError, TypeError, OverflowError, OSError):
        pass
    return result


def compare_recovery(before: dict[str, Any], after: dict[str, Any],
                     incident: dict[str, Any] | None = None) -> dict[str, Any]:
    """比较两个只读观察点，不将一致结果解释成全时段稳定或设备验收通过。"""
    result = {"status": "pending", "scope": "recovery-observations",
              "changes": [], "elapsedSeconds": None, "newReportCount": None}
    if incident is not None:
        result["incident"] = _incident_times(incident)

    def strings(items):
        return isinstance(items, list) and all(isinstance(x, str) and x.strip() for x in items)

    for sample in (before, after):
        if not isinstance(sample, dict):
            return result
        t = sample.get("time")
        if type(t) not in (float, int) or not 0 < t < 1e12 or not math.isfinite(t):
            return result
        if any(type(sample.get(k)) is not int or sample[k] <= 0 for k in ("pid", "daemon")):
            return result
        if type(sample.get("normal")) is not bool or sample.get("reportsComplete") is not True:
            return result
        if not sample.get("modules") or not strings(sample["modules"]):
            return result
        reports = sample.get("reports")
        if not isinstance(reports, dict) or not reports or not all(
            isinstance(k, str) and k.strip() and strings(v) for k, v in reports.items()
        ):
            return result
    for field in ("deviceHash", "bootHash"):
        digest = before.get(field)
        if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest) or digest != after.get(field):
            return result
    if after["time"] <= before["time"] or before["reports"].keys() != after["reports"].keys():
        return result
    result["elapsedSeconds"] = round(after["time"] - before["time"], 3)
    changes = result["changes"]
    for field in ("pid", "daemon"):
        if before[field] != after[field]:
            changes.append(field)
    if not before["normal"] or not after["normal"]:
        changes.append("markerObserved")
    if sorted(before["modules"]) != sorted(after["modules"]):
        changes.append("modules")
    result["newReportCount"] = sum(
        len(set(names) - set(before["reports"][kind])) for kind, names in after["reports"].items()
    )
    if result["newReportCount"]:
        changes.append("reports")
    if any(set(names) - set(after["reports"][kind]) for kind, names in before["reports"].items()):
        changes.append("reportsRemoved")
    if incident is not None:
        times = result["incident"]
        if times["detectionDeltaSeconds"] is None or times["detectionDeltaSeconds"] < 0:
            return result
        if any(before["time"] <= datetime.fromisoformat(times[key]).timestamp() <= after["time"]
               for key in ("mtimeUTC", "detectedUTC")):
            changes.append("incidentInWindow")
    result["status"] = "different" if changes else "match"
    return result


def compare_recovery_series(samples: list[dict[str, Any]],
                            incident: dict[str, Any] | None = None) -> dict[str, Any]:
    """按采集顺序核每段，保留两端相同但中途出现的异常。"""
    report = {"scope": "recovery-series", "status": "pending", "changes": [],
              "sampleCount": len(samples), "elapsedSeconds": None, "maxGapSeconds": None,
              "newReportCount": None, "intervals": []}
    if incident is not None:
        report["incident"] = _incident_times(incident)
    if len(samples) < 2:
        return report
    changes = set()
    gaps = []
    new_reports = set()
    incomplete = False
    for index, (left, right) in enumerate(zip(samples, samples[1:])):
        pair = compare_recovery(left, right, incident)
        report["intervals"].append({"fromIndex": index, "toIndex": index + 1,
                                    "status": pair["status"], "changes": pair["changes"],
                                    "elapsedSeconds": pair["elapsedSeconds"]})
        changes.update(pair["changes"])
        if pair["status"] == "pending":
            incomplete = True
            continue
        gaps.append(right["time"] - left["time"])
        for kind, names in right["reports"].items():
            new_reports.update((kind, n) for n in set(names) - set(left["reports"][kind]))
    report["changes"] = sorted(changes)
    if not incomplete:
        report.update(status="different" if changes else "match",
                      elapsedSeconds=round(samples[-1]["time"] - samples[0]["time"], 3),
                      maxGapSeconds=round(max(gaps), 3), newReportCount=len(new_reports))
    return report


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path, help="original !re evidence JSON")
    parser.add_argument("replica", type=Path, help="replica !re evidence JSON")
    parser.add_argument("--recovery", action="store_true", help="compare two recovery observations")
    parser.add_argument("--between", type=Path, action="append", help="intermediate recovery JSON, repeat in observation order")
    parser.add_argument("--incident", type=Path, help="optional incident timestamps for --recovery")
    parser.add_argument("--scenario", type=Path, help="optional scenario requirements JSON")
    parser.add_argument("--out", type=Path, help="write the complete comparison report here")
    parser.add_argument(
        "--fail-on-pending",
        action="store_true",
        help="return 1 instead of 3 when required observations are missing",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        original = load_json(args.original)
        replica = load_json(args.replica)
        scenario = load_json(args.scenario) if args.scenario else None
        if not isinstance(original, dict) or not isinstance(replica, dict):
            raise ValueError("evidence root must be a JSON object")
        if scenario is not None and not isinstance(scenario, dict):
            raise ValueError("scenario root must be a JSON object")
        if args.recovery:
            if args.scenario:
                raise ValueError("--scenario cannot be combined with --recovery")
            incident = load_json(args.incident) if args.incident else None
            if args.incident and not isinstance(incident, dict):
                raise ValueError("incident root must be a JSON object")
            if args.between:
                samples = [original, *(load_json(path) for path in args.between), replica]
                report = compare_recovery_series(samples, incident)
            else:
                report = compare_recovery(original, replica, incident)
        else:
            if args.incident or args.between:
                raise ValueError("--incident and --between require --recovery")
            report = compare_documents(original, replica, scenario)
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    encoded = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(encoded, encoding="utf-8")
    print(encoded, end="")

    if report["status"] == "match":
        return 0
    if report["status"] == "different":
        return 1
    return 1 if args.fail_on_pending else 3


if __name__ == "__main__":
    raise SystemExit(main())

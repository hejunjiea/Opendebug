#!/usr/bin/env python3
"""Build a selector coverage map from IDA, original and replica evidence."""

from __future__ import annotations

import argparse
import csv
import json
import re
import sys
from pathlib import Path
from typing import Any


CLASS_COMMAND_RE = re.compile(r"^!re\s+class\s+([^\s]+)")
SELECTOR_COMMAND_RE = re.compile(r"^!re\s+selector\s+(\S+)\s+(\S+)")
HOOK_LOG_RE = re.compile(r"\[TANHook\].*[+-]\[([^\s]+)\s+([^\]]+)\]")
OWNER_RE = re.compile(r"^owner=(.+)$", re.MULTILINE)
SELECTOR_OUTPUT_RE = re.compile(r"^selector=(.+)$", re.MULTILINE)


def load_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise ValueError(f"file not found: {path}") from None
    except json.JSONDecodeError as error:
        raise ValueError(f"invalid JSON in {path}: {error}") from error


def normalize_class(value: str) -> str:
    value = value.strip()
    return value[1:] if value.startswith("+") else value


def add_item(target: dict[tuple[str, str], dict[str, Any]], cls: str,
             selector: str, source: str, address: str | None = None) -> None:
    cls = normalize_class(cls)
    selector = selector.strip()
    if not cls or cls.startswith("0x") or not selector:
        return
    key = (cls, selector)
    item = target.setdefault(
        key,
        {"class": cls, "selector": selector, "addresses": [], "sources": []},
    )
    if source not in item["sources"]:
        item["sources"].append(source)
    if address and address not in item["addresses"]:
        item["addresses"].append(address)


def parse_evidence(path: Path) -> tuple[dict[tuple[str, str], dict[str, Any]], set[str]]:
    document = load_json(path)
    if not isinstance(document, dict) or not isinstance(document.get("records"), list):
        raise ValueError(f"invalid evidence document: {path}")
    selectors: dict[tuple[str, str], dict[str, Any]] = {}
    classes: set[str] = set()
    for record in document["records"]:
        if not isinstance(record, dict):
            continue
        command = str(record.get("command", "")).strip()
        output = str(record.get("output", ""))
        match = CLASS_COMMAND_RE.match(command)
        if match:
            classes.add(match.group(1))
        match = SELECTOR_COMMAND_RE.match(command)
        if match and "found=no" not in output.splitlines():
            owner_match = OWNER_RE.search(output)
            selector_match = SELECTOR_OUTPUT_RE.search(output)
            # Both fields come from the resolved method, including older captures.
            if owner_match and selector_match:
                add_item(selectors, owner_match.group(1), selector_match.group(1), str(path))
        # A trace/hook command only registers an observer. Count a selector as
        # observed after a matching invocation appears in its hook log.
        for log_match in HOOK_LOG_RE.finditer(output):
            add_item(selectors, log_match.group(1), log_match.group(2), str(path))
    return selectors, classes


def parse_selector_list(path: Path, source: str) -> dict[tuple[str, str], dict[str, Any]]:
    value = load_json(path)
    if isinstance(value, dict):
        value = value.get("selectors", value.get("items", []))
    if not isinstance(value, list):
        raise ValueError(f"{path} must be an array or contain selectors/items array")
    result: dict[tuple[str, str], dict[str, Any]] = {}
    for entry in value:
        if isinstance(entry, str):
            if "|" not in entry:
                raise ValueError(f"selector entry must be Class|selector: {entry}")
            cls, selector = entry.split("|", 1)
            add_item(result, cls, selector, source)
            continue
        if not isinstance(entry, dict):
            raise ValueError(f"invalid selector entry: {entry!r}")
        cls = entry.get("class") or entry.get("className")
        selector = entry.get("selector") or entry.get("name")
        if not cls or not selector:
            raise ValueError(f"selector entry needs class/selector: {entry!r}")
        selector = str(selector)
        if selector.startswith(".cxx_") or selector in {
            "__deallocating__",
            "__destroy_helper_block_",
            "__copy_helper_block_",
        }:
            continue
        add_item(result, str(cls), str(selector), source,
                 str(entry.get("address")) if entry.get("address") else None)
    return result


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--original", type=Path)
    parser.add_argument("--replica", type=Path)
    parser.add_argument("--ida", type=Path)
    parser.add_argument("--implemented", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--csv", type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not any((args.original, args.replica, args.ida, args.implemented)):
        print("error: provide at least one input", file=sys.stderr)
        return 2
    try:
        original, original_classes = parse_evidence(args.original) if args.original else ({}, set())
        replica, replica_classes = parse_evidence(args.replica) if args.replica else ({}, set())
        ida = parse_selector_list(args.ida, "ida") if args.ida else {}
        implemented = parse_selector_list(args.implemented, "implemented") if args.implemented else {}
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    keys = set(original) | set(replica) | set(ida) | set(implemented)
    items: list[dict[str, Any]] = []
    for key in sorted(keys):
        template = implemented.get(key) or ida.get(key) or original.get(key) or replica.get(key)
        item = {
            "class": key[0],
            "selector": key[1],
            "addresses": template["addresses"] if template else [],
            "implemented": key in implemented,
            "inIDA": key in ida,
            "originalObserved": key in original,
            "replicaObserved": key in replica,
        }
        if item["implemented"] and item["originalObserved"] and item["replicaObserved"]:
            status = "verified"
        elif item["implemented"] and item["inIDA"]:
            status = "implemented-not-tested"
        elif item["implemented"]:
            status = "extra-in-source"
        elif item["originalObserved"]:
            status = "missing-in-replica"
        elif item["inIDA"]:
            status = "unimplemented"
        else:
            status = "pending"
        item["status"] = status
        items.append(item)

    counts: dict[str, int] = {}
    for item in items:
        counts[item["status"]] = counts.get(item["status"], 0) + 1
    report = {
        "format": "odebug-re-coverage-v1",
        "counts": counts,
        "classes": {
            "original": sorted(original_classes),
            "replica": sorted(replica_classes),
            "implemented": sorted({key[0] for key in implemented}),
            "ida": sorted({key[0] for key in ida}),
        },
        "selectors": items,
    }
    encoded = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(encoded, encoding="utf-8")
    if args.csv:
        args.csv.parent.mkdir(parents=True, exist_ok=True)
        with args.csv.open("w", newline="", encoding="utf-8") as file:
            writer = csv.DictWriter(
                file,
                fieldnames=[
                    "class", "selector", "status", "implemented", "inIDA",
                    "originalObserved", "replicaObserved", "addresses",
                ],
            )
            writer.writeheader()
            for item in items:
                row = dict(item)
                row["addresses"] = ",".join(item["addresses"])
                writer.writerow(row)
    print(encoded, end="")
    return 0 if not counts.get("missing-in-replica") else 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Compare two ODebug IDA evidence JSON files."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any


def load(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"{path} root must be an object")
    return value


def methods(document: dict[str, Any]) -> dict[tuple[str, str], dict[str, Any]]:
    values = document.get("methods", document.get("selectors", []))
    result = {}
    for value in values if isinstance(values, list) else []:
        if not isinstance(value, dict):
            continue
        key = (
            str(value.get("class", "")).lstrip("+"),
            str(value.get("selector", "")),
        )
        if all(key):
            result[key] = value
    return result


def call_edges(document: dict[str, Any]) -> set[tuple[str, str]]:
    edges = set()
    for (cls, selector), value in methods(document).items():
        source = f"{cls}|{selector}"
        for callee in value.get("callees", []):
            edges.add((source, str(callee)))
    return edges


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--original", type=Path, required=True)
    parser.add_argument("--replica", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    original = load(args.original)
    replica = load(args.replica)
    original_methods = methods(original)
    replica_methods = methods(replica)
    original_keys = set(original_methods)
    replica_keys = set(replica_methods)
    original_edges = call_edges(original)
    replica_edges = call_edges(replica)

    report = {
        "schema": "odebug-ida-diff-v1",
        "original": str(args.original),
        "replica": str(args.replica),
        "counts": {
            "originalMethods": len(original_methods),
            "replicaMethods": len(replica_methods),
            "missingMethods": len(original_keys - replica_keys),
            "extraMethods": len(replica_keys - original_keys),
            "missingCallEdges": len(original_edges - replica_edges),
            "extraCallEdges": len(replica_edges - original_edges),
        },
        "missingMethods": [
            {
                "class": cls,
                "selector": selector,
                "idaOffset": original_methods[(cls, selector)].get("idaOffset"),
            }
            for cls, selector in sorted(original_keys - replica_keys)
        ],
        "extraMethods": [
            {
                "class": cls,
                "selector": selector,
                "idaOffset": replica_methods[(cls, selector)].get("idaOffset"),
            }
            for cls, selector in sorted(replica_keys - original_keys)
        ],
        "missingCallEdges": [
            {"from": source, "to": target}
            for source, target in sorted(original_edges - replica_edges)
        ],
        "extraCallEdges": [
            {"from": source, "to": target}
            for source, target in sorted(replica_edges - original_edges)
        ],
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps(report["counts"], sort_keys=True))
    return 0 if not any(report["counts"][key] for key in (
        "missingMethods", "extraMethods", "missingCallEdges", "extraCallEdges"
    )) else 1


if __name__ == "__main__":
    raise SystemExit(main())

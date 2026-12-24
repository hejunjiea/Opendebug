#!/usr/bin/env python3
"""Validate that replica implementations retain traceable IDA evidence."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path


EVIDENCE_RE = re.compile(r"ida[:=]\s*(0x[0-9A-Fa-f]+)")
TRIVIAL_ACCESSOR_CALLEES = {
    "_objc_autoreleaseReturnValue",
    "_objc_destroyWeak",
    "_objc_loadWeakRetained",
    "_objc_release",
    "_objc_retain",
    "_objc_retainAutoreleasedReturnValue",
    "_objc_setProperty_atomic",
    "_objc_setProperty_atomic_copy",
    "_objc_setProperty_nonatomic",
    "_objc_setProperty_nonatomic_copy",
    "_objc_storeStrong",
    "_objc_storeWeak",
}


def load(path: Path) -> dict:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"{path} root must be an object")
    return value


def method_entries(document: dict, side: str, violations: list[dict]) -> list[dict]:
    values = document.get("methods", document.get("selectors"))
    if "methods" not in document and "selectors" not in document:
        reason = "missing-methods"
    elif not isinstance(values, list):
        reason = "invalid-methods"
    else:
        entries = [
            item for item in values
            if isinstance(item, dict)
            and isinstance(item.get("class"), str) and item["class"].lstrip("+").strip()
            and isinstance(item.get("selector"), str) and item["selector"].strip()
        ]
        if entries:
            return entries
        reason = "empty-methods"
    violations.append({"kind": "invalid-export", "input": side, "reason": reason})
    return []


def normalize_offset(value: str | None) -> int | None:
    if not value:
        return None
    try:
        return int(value, 0)
    except (TypeError, ValueError):
        return None


def unique_implementations(entries: list[dict]) -> list[dict]:
    result: dict[tuple[str, str, str], dict] = {}
    for entry in entries:
        key = (
            str(entry.get("class", "")).lstrip("+"),
            str(entry.get("selector", "")),
            str(entry.get("kind") or ""),
        )
        if not all(key[:2]):
            continue
        current = result.get(key)
        current_has_evidence = (
            bool(EVIDENCE_RE.search(current.get("evidence") or ""))
            if current
            else False
        )
        entry_has_evidence = bool(EVIDENCE_RE.search(entry.get("evidence") or ""))
        if current is None or (entry_has_evidence and not current_has_evidence):
            result[key] = entry
    return sorted(
        result.values(),
        key=lambda item: (
            str(item.get("class", "")),
            str(item.get("selector", "")),
            str(item.get("kind", "")),
        ),
    )


def is_trivial_synthesized_accessor(
    implementation: dict,
    original: dict,
) -> bool:
    if implementation.get("hookMode") != "property-synthesized":
        return False
    if original.get("hookXrefs") or original.get("referencedStrings"):
        return False
    callees = original.get("callees") or []
    return all(callee in TRIVIAL_ACCESSOR_CALLEES for callee in callees)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ida", type=Path, required=True)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument(
        "--allow-unannotated-constants",
        action="store_false",
        dest="require_evidence_for_constants",
        default=True,
        help="do not require evidence comments solely because IDA found constants",
    )
    parser.add_argument(
        "--ignore-not-in-ida",
        action="store_true",
        help="ignore replica-only helpers and system API overrides",
    )
    args = parser.parse_args()
    ida = load(args.ida)
    source = load(args.source)
    # 导出必须包含可用于匹配的方法，避免空输入被当作验收通过。
    violations = []
    originals = method_entries(ida, "ida", violations)
    sources = method_entries(source, "source", violations)
    ida_methods = {
        (
            str(item["class"]).lstrip("+"),
            str(item["selector"]),
            str(item.get("kind") or ""),
        ): item
        for item in originals
    }
    ida_offsets = {
        normalize_offset(item.get("idaOffset"))
        for item in ida_methods.values()
        if normalize_offset(item.get("idaOffset")) is not None
    }
    ida_kinds = {}
    for method_key in ida_methods:
        ida_kinds.setdefault(method_key[:2], []).append(method_key)
    implementations = [] if violations else unique_implementations(sources)
    checked = len(implementations)
    for implementation in implementations:
        key = (
            str(implementation.get("class", "")).lstrip("+"),
            str(implementation.get("selector", "")),
            str(implementation.get("kind") or ""),
        )
        # Historical exports may omit the method kind on either side.
        original = ida_methods.get(key) or ida_methods.get((*key[:2], ""))
        if original is None and not key[2]:
            candidates = ida_kinds.get(key[:2], [])
            if len(candidates) == 1:
                original = ida_methods[candidates[0]]
        if not original:
            if args.ignore_not_in_ida:
                continue
            violations.append(
                {
                    "kind": "not-in-ida",
                    "class": key[0],
                    "selector": key[1],
                    "file": implementation.get("file"),
                    "line": implementation.get("line"),
                }
            )
            continue
        evidence_text = implementation.get("evidence") or ""
        match = EVIDENCE_RE.search(evidence_text)
        evidence_offset = normalize_offset(match.group(1)) if match else None
        requires_evidence = (
            implementation.get("hookMode") in ("hook", "runtime-hook")
            or (
                args.require_evidence_for_constants
                and not is_trivial_synthesized_accessor(implementation, original)
                and (
                    bool(original.get("layoutCandidates"))
                    or bool(original.get("referencedStrings"))
                )
            )
        )
        if requires_evidence and evidence_offset is None:
            violations.append(
                {
                    "kind": "missing-evidence",
                    "class": key[0],
                    "selector": key[1],
                    "file": implementation.get("file"),
                    "line": implementation.get("line"),
                }
            )
        if evidence_offset is not None and evidence_offset not in ida_offsets:
            violations.append(
                {
                    "kind": "unknown-evidence-offset",
                    "class": key[0],
                    "selector": key[1],
                    "idaOffset": f"0x{evidence_offset:X}",
                    "file": implementation.get("file"),
                    "line": implementation.get("line"),
                }
            )
        elif evidence_offset is not None:
            expected_offset = normalize_offset(original.get("idaOffset"))
            if expected_offset is not None and evidence_offset != expected_offset:
                violations.append(
                    {
                        "kind": "mismatched-evidence-offset",
                        "class": key[0],
                        "selector": key[1],
                        "methodKind": key[2],
                        "idaOffset": f"0x{evidence_offset:X}",
                        "expectedIdaOffset": f"0x{expected_offset:X}",
                        "file": implementation.get("file"),
                        "line": implementation.get("line"),
                    }
                )
    report = {
        "schema": "odebug-evidence-lint-v1",
        "checkedMethods": checked,
        "violationCount": len(violations),
        "violations": violations,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps({"checked": checked, "violations": len(violations)}))
    return 0 if not violations else 1


if __name__ == "__main__":
    raise SystemExit(main())

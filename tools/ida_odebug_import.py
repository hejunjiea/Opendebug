#!/usr/bin/env python3
"""Import ODebug runtime evidence into IDA by imageBase + idaOffset."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

import ida_auto
import ida_nalt
import idc


OWNER_RE = re.compile(r"^owner=(.+)$", re.MULTILINE)
SELECTOR_RE = re.compile(r"^selector=(.+)$", re.MULTILINE)
OFFSET_RE = re.compile(r"^idaOffset=(0x[0-9A-Fa-f]+)$", re.MULTILINE)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--color", type=lambda value: int(value, 0), default=0x90EE90)
    return parser.parse_args(idc.ARGV[1:] if len(idc.ARGV) > 1 else [])


def normalize(document: dict) -> list[dict]:
    items = []
    methods = document.get("methods")
    if isinstance(methods, list):
        for method in methods:
            if not isinstance(method, dict) or not method.get("idaOffset"):
                continue
            items.append(
                {
                    "class": method.get("class", ""),
                    "selector": method.get("selector", ""),
                    "idaOffset": method["idaOffset"],
                    "source": "ida-evidence",
                }
            )
    records = document.get("records")
    if isinstance(records, list):
        for record in records:
            if not isinstance(record, dict):
                continue
            output = str(record.get("output", ""))
            owner = OWNER_RE.search(output)
            selector = SELECTOR_RE.search(output)
            offset = OFFSET_RE.search(output)
            if owner and selector and offset:
                items.append(
                    {
                        "class": owner.group(1).strip(),
                        "selector": selector.group(1).strip(),
                        "idaOffset": offset.group(1),
                        "source": str(record.get("command", "runtime")),
                    }
                )
    dedup = {}
    for item in items:
        dedup[(item["class"], item["selector"], item["idaOffset"].lower())] = item
    return sorted(dedup.values(), key=lambda item: (item["idaOffset"], item["class"], item["selector"]))


def main() -> int:
    args = parse_args()
    ida_auto.auto_wait()
    document = json.loads(args.evidence.read_text(encoding="utf-8"))
    image_base = ida_nalt.get_imagebase()
    imported = []
    skipped = []
    for item in normalize(document):
        offset = int(item["idaOffset"], 0)
        ea = image_base + offset
        if idc.get_func_attr(ea, idc.FUNCATTR_START) == idc.BADADDR:
            skipped.append({**item, "reason": "no-function-at-address", "address": f"0x{ea:X}"})
            continue
        comment = (
            f"ODEBUG {item['source']}: class={item['class']} "
            f"selector={item['selector']} idaOffset={item['idaOffset']}"
        )
        existing = idc.get_cmt(ea, 1) or ""
        if "ODEBUG " not in existing:
            idc.set_cmt(ea, (existing + "\n" + comment).strip(), 1)
        if hasattr(idc, "set_color"):
            try:
                idc.set_color(ea, idc.CIC_ITEM, args.color)
            except Exception:
                pass
        imported.append({**item, "address": f"0x{ea:X}"})
    report = {
        "schema": "odebug-ida-import-v1",
        "imageBase": f"0x{image_base:X}",
        "importedCount": len(imported),
        "skippedCount": len(skipped),
        "imported": imported,
        "skipped": skipped,
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"imported {len(imported)} ODebug evidence records into IDA")
    return 0


if __name__ == "__main__":
    main()

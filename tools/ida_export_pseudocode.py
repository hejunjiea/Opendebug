#!/usr/bin/env python3
"""Export Hex-Rays pseudocode for selected Objective-C classes."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
from pathlib import Path

import ida_auto
import ida_hexrays
import ida_nalt
import idautils
import idc

from ida_lines import tag_remove


METHOD_RE = re.compile(r"^([+-])\[(.+?)\s+(.+)\]$")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--class", action="append", dest="classes", default=[])
    parser.add_argument("--evidence", type=Path)
    parser.add_argument("--include-compiler-generated", action="store_true")
    return parser.parse_args(idc.ARGV[1:] if len(idc.ARGV) > 1 else [])


def safe_name(value: str) -> str:
    return re.sub(r"[^A-Za-z0-9_.-]+", "_", value).strip("_") or "method"


def sha256_file(path: Path) -> str | None:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as file:
            for chunk in iter(lambda: file.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return None


def evidence_methods(path: Path, classes: set[str]) -> list[dict]:
    document = json.loads(path.read_text(encoding="utf-8"))
    values = document.get("methods", document.get("selectors", []))
    result = []
    for value in values if isinstance(values, list) else []:
        if not isinstance(value, dict):
            continue
        class_name = str(value.get("class", "")).lstrip("+")
        if classes and class_name not in classes:
            continue
        result.append(value)
    return result


def main() -> int:
    args = parse_args()
    ida_auto.auto_wait()
    if not ida_hexrays.init_hexrays_plugin():
        print("Hex-Rays decompiler is unavailable")
        return 1
    args.out.mkdir(parents=True, exist_ok=True)
    code_dir = args.out / "pseudocode"
    code_dir.mkdir(parents=True, exist_ok=True)
    classes = set(args.classes)
    selected = evidence_methods(args.evidence, classes) if args.evidence else []
    if not selected:
        for ea in idautils.Functions():
            name = idc.get_func_name(ea) or ""
            match = METHOD_RE.match(name)
            if not match:
                continue
            kind, class_name, selector = match.groups()
            if classes and class_name not in classes:
                continue
            selected.append(
                {
                    "class": class_name,
                    "selector": selector,
                    "kind": "class" if kind == "+" else "instance",
                    "address": f"0x{ea:X}",
                    "name": name,
                }
            )
    selected_before_filter = len(selected)
    if not args.include_compiler_generated:
        selected = [
            method for method in selected
            if not str(method.get("selector", "")).startswith(".cxx_")
            and str(method.get("selector", "")) not in {
                "__deallocating__",
                "__destroy_helper_block_",
                "__copy_helper_block_",
            }
        ]
    excluded_compiler_generated = selected_before_filter - len(selected)

    image_base = ida_nalt.get_imagebase()
    input_path = Path(ida_nalt.get_input_file_path())
    manifest = []
    for method in selected:
        try:
            ea = int(method.get("address", "0"), 0)
        except (TypeError, ValueError):
            continue
        filename = safe_name(
            f"{method.get('class')}-{method.get('selector')}-{ea:X}.c"
        )
        output_path = code_dir / filename
        entry = {
            "class": method.get("class"),
            "selector": method.get("selector"),
            "kind": method.get("kind"),
            "address": f"0x{ea:X}",
            "idaOffset": f"0x{ea - image_base:X}",
            "file": str(output_path),
        }
        try:
            cfunc = ida_hexrays.decompile(ea)
            if cfunc is None:
                raise RuntimeError("decompile returned None")
            code = tag_remove(str(cfunc))
            method_sign = "+" if method.get("kind") == "class" else "-"
            header = (
                f"// evidence: ida:0x{ea - image_base:X} "
                f"selector={method_sign}[{method.get('class')} {method.get('selector')}]\n"
                f"// runtime address: 0x{ea:X}\n\n"
            )
            output_path.write_text(header + code + "\n", encoding="utf-8")
            entry["success"] = True
        except Exception as error:
            entry["success"] = False
            entry["error"] = str(error)
        manifest.append(entry)
    document = {
        "schema": "odebug-ida-pseudocode-v1",
        "classFilters": sorted(classes),
        "evidence": str(args.evidence) if args.evidence else None,
        "evidenceSha256": sha256_file(args.evidence) if args.evidence else None,
        "imageBase": f"0x{image_base:X}",
        "input": str(input_path),
        "inputSha256": sha256_file(input_path),
        "compilerGeneratedIncluded": args.include_compiler_generated,
        "excludedCompilerGeneratedCount": excluded_compiler_generated,
        "methodCount": len(manifest),
        "successCount": sum(bool(item.get("success")) for item in manifest),
        "failureCount": sum(not bool(item.get("success")) for item in manifest),
        "methods": manifest,
    }
    (args.out / "manifest.json").write_text(
        json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(
        f"exported {document['successCount']}/{document['methodCount']} "
        f"pseudocode methods to {args.out}"
    )
    return 0 if document["successCount"] == document["methodCount"] else 1


if __name__ == "__main__":
    main()

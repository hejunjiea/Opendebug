#!/usr/bin/env python3
"""IDA/IDAPython exporter for ODebug replica coverage.

Run inside IDA or headlessly:
  idat64 -A -S"tools/ida_re_export.py --out analysis/ida-selectors.json" binary
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

import ida_auto
import ida_nalt
import idautils
import idc


METHOD_RE = re.compile(r"^([+-])\[(.+?)\s+(.+)\]$")
HOOK_APIS = (
    "MSHookMessageEx",
    "MSHookFunction",
    "method_setImplementation",
    "method_exchangeImplementations",
    "class_replaceMethod",
)
CLASS_REF_RE = re.compile(r"^classRef_(.+?)(?:_[0-9]+)?$")
LAYOUT_APIS = (
    "CGRectMake",
    "CGPointMake",
    "CGSizeMake",
    "UIEdgeInsetsMake",
    "CGAffineTransformMake",
    "systemFontOfSize",
    "fontWithName",
    "cornerRadius",
    "constraintEqualToConstant",
)
LAYOUT_SELECTOR_WORDS = (
    "layout",
    "frame",
    "bounds",
    "size",
    "position",
    "edge",
    "inset",
    "width",
    "height",
    "radius",
    "origin",
    "center",
)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--include-strings", action="store_true")
    return parser.parse_args(idc.ARGV[1:] if len(idc.ARGV) > 1 else [])


def sha256_file(path: Path) -> str | None:
    try:
        digest = hashlib.sha256()
        with path.open("rb") as file:
            for chunk in iter(lambda: file.read(1024 * 1024), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return None


def ea_text(ea: int) -> str:
    return f"0x{ea:X}"


def function_name(ea: int) -> str:
    return idc.get_func_name(ea) or idc.get_name(ea) or ea_text(ea)


def unique_limited(values, limit: int) -> list:
    result = []
    seen = set()
    for value in values:
        if value in seen:
            continue
        seen.add(value)
        result.append(value)
        if len(result) >= limit:
            break
    return result


def string_at_instruction(ea: int) -> str | None:
    for operand_index in range(3):
        value = idc.get_operand_value(ea, operand_index)
        if value == idc.BADADDR or value is None:
            continue
        raw = idc.get_strlit_contents(value, -1, idc.STRTYPE_C)
        if not raw:
            continue
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError:
            continue
        if text:
            return text
    return None


def referenced_names(ea: int) -> list[str]:
    result = []
    for ref in idautils.DataRefsFrom(ea):
        name = idc.get_name(ref) or ""
        if name:
            result.append(name)
    return result


def resolve_hook_targets() -> list[dict]:
    by_function: dict[int, list[tuple[int, str]]] = {}
    for ea, name in idautils.Names():
        if name.startswith("__imp__") or not any(api in name for api in HOOK_APIS):
            continue
        for ref in idautils.CodeRefsTo(ea, False):
            caller = idc.get_func_attr(ref, idc.FUNCATTR_START)
            if caller != idc.BADADDR:
                by_function.setdefault(caller, []).append((ref, name))

    hook_xrefs = []
    for function_ea in sorted(by_function):
        items = list(idautils.FuncItems(function_ea))
        calls = dict(by_function[function_ea])
        register_classes: dict[str, str] = {}
        register_kinds: dict[str, str] = {}
        register_selectors: dict[str, str] = {}
        pending_string = None
        for item_ea in items:
            mnemonic = (idc.print_insn_mnem(item_ea) or "").upper()
            destination = idc.print_operand(item_ea, 0).strip().upper()
            source = idc.print_operand(item_ea, 1).strip().upper()
            names = referenced_names(item_ea)
            line = (idc.generate_disasm_line(item_ea, 0) or "").lower()

            candidate = string_at_instruction(item_ea)
            if candidate:
                pending_string = candidate
            if mnemonic == "LDR":
                for ref_name in names:
                    if ref_name.startswith("selRef_"):
                        register_selectors[destination] = ref_name[len("selRef_"):]
                    match = CLASS_REF_RE.match(ref_name)
                    if match:
                        register_classes[destination] = match.group(1)
            elif mnemonic in {"ADRP", "ADR", "ADRL"}:
                for ref_name in names:
                    match = CLASS_REF_RE.match(ref_name)
                    if match:
                        register_classes[destination] = match.group(1)
            elif mnemonic == "MOV":
                if source in register_classes:
                    register_classes[destination] = register_classes[source]
                    register_kinds[destination] = register_kinds.get(source, "instance")
                if source in register_selectors:
                    register_selectors[destination] = register_selectors[source]

            if "_objc_getclass" in line or "_objc_getmetaclass" in line:
                if pending_string and re.fullmatch(
                    r"[A-Za-z_$][A-Za-z0-9_.$]*", pending_string
                ):
                    register_classes["X0"] = pending_string
                    register_kinds["X0"] = (
                        "class" if "_objc_getmetaclass" in line else "instance"
                    )

            api_name = calls.get(item_ea)
            if api_name is None:
                continue
            target_class = register_classes.get("X0")
            target_selector = register_selectors.get("X1")
            target_kind = register_kinds.get("X0") if target_class else None
            if target_class and target_selector:
                target_resolution = "static-resolved"
            elif target_class or target_selector:
                target_resolution = "static-partial"
            else:
                target_resolution = "unknown"
            hook_xrefs.append(
                {
                    "api": api_name,
                    "address": ea_text(item_ea),
                    "idaOffset": ea_text(item_ea - ida_nalt.get_imagebase()),
                    "functionAddress": ea_text(function_ea),
                    "functionName": function_name(function_ea),
                    "targetClass": target_class,
                    "targetSelector": target_selector,
                    "targetKind": target_kind,
                    "targetResolution": target_resolution,
                }
            )
    return hook_xrefs


def main() -> int:
    args = parse_args()
    ida_auto.auto_wait()
    image_base = ida_nalt.get_imagebase()
    input_path = Path(ida_nalt.get_input_file_path())
    functions = list(idautils.Functions())
    function_set = set(functions)
    callers: dict[int, list[int]] = {ea: [] for ea in functions}
    callees: dict[int, list[int]] = {ea: [] for ea in functions}

    for source_ea in functions:
        for item_ea in idautils.FuncItems(source_ea):
            for target in idautils.CodeRefsFrom(item_ea, False):
                target_func = idc.get_func_attr(target, idc.FUNCATTR_START)
                if target_func in function_set and target_func != source_ea:
                    callees[source_ea].append(target_func)
            for source_ref in idautils.CodeRefsTo(item_ea, False):
                caller = idc.get_func_attr(source_ref, idc.FUNCATTR_START)
                if caller in function_set and caller != source_ea:
                    callers[source_ea].append(caller)

    string_values = {}
    strings = []
    if args.include_strings:
        for item in idautils.Strings():
            text = str(item)
            string_values[item.ea] = text
            if ":" in text and " " not in text:
                strings.append(
                    {
                        "value": text,
                        "address": ea_text(item.ea),
                        "idaOffset": ea_text(item.ea - image_base),
                    }
                )

    hook_xrefs = resolve_hook_targets()
    target_methods = {}

    methods = []
    classes: set[str] = set()
    for ea in functions:
        name = idc.get_func_name(ea) or idc.get_name(ea) or ""
        match = METHOD_RE.match(name)
        if not match:
            continue
        kind, class_name, selector = match.groups()
        classes.add(class_name.lstrip("+"))
        referenced_strings = []
        immediates = []
        numeric_immediates = []
        layout_candidates = []
        callee_names = unique_limited(
            [function_name(callee) for callee in callees.get(ea, [])], 200
        )
        for callee_name in callee_names:
            if any(api in callee_name for api in LAYOUT_APIS):
                layout_candidates.append({"kind": "api", "name": callee_name})
        selector_lower = selector.lower()
        layout_context = any(word in selector_lower for word in LAYOUT_SELECTOR_WORDS)
        for item_ea in idautils.FuncItems(ea):
            targets = set(idautils.CodeRefsFrom(item_ea, False))
            targets.update(idautils.DataRefsFrom(item_ea))
            for target in targets:
                if target in string_values:
                    referenced_strings.append(string_values[target])
            if idc.print_insn_mnem(item_ea):
                for operand_index in range(3):
                    operand = idc.print_operand(item_ea, operand_index)
                    if operand.startswith("#"):
                        immediates.append(operand)
                        if "@PAGE" not in operand and "Ref_" not in operand:
                            numeric_immediates.append(operand)
                            if layout_context:
                                layout_candidates.append(
                                    {"kind": "immediate", "value": operand}
                                )
        layout_unique = []
        layout_seen = set()
        for candidate in layout_candidates:
            key = (
                candidate.get("kind"),
                candidate.get("name") or candidate.get("value"),
            )
            if key in layout_seen:
                continue
            layout_seen.add(key)
            layout_unique.append(candidate)
        method = (
            {
                "class": class_name,
                "selector": selector,
                "kind": "class" if kind == "+" else "instance",
                "address": ea_text(ea),
                "idaOffset": ea_text(ea - image_base),
                "name": name,
                "prototype": idc.get_type(ea) or "",
                "segment": idc.get_segm_name(ea) or "",
                "mnemonic": idc.print_insn_mnem(ea) or "",
                "callers": unique_limited(
                    [function_name(caller) for caller in callers.get(ea, [])], 200
                ),
                "callees": callee_names,
                "referencedStrings": unique_limited(referenced_strings, 100),
                "immediates": unique_limited(immediates, 100),
                "numericImmediates": unique_limited(numeric_immediates, 100),
                "layoutCandidates": layout_unique[:200],
                "hookXrefs": [],
            }
        )
        methods.append(method)

    for method in methods:
        method_key = (method["class"], method["selector"], method["kind"])
        target_methods[method_key] = method
    fallback_methods = {}
    for method in methods:
        fallback_methods.setdefault((method["class"], method["selector"]), []).append(method)
    for hook in hook_xrefs:
        class_name = hook.get("targetClass")
        selector = hook.get("targetSelector")
        if not class_name or not selector:
            continue
        kind = hook.get("targetKind")
        target = target_methods.get((class_name, selector, kind))
        if target is None and kind is None:
            candidates = fallback_methods.get((class_name, selector), [])
            if len(candidates) == 1:
                target = candidates[0]
        if target is None:
            continue
        hook["targetMethodAddress"] = target["address"]
        hook["targetMethodIdaOffset"] = target["idaOffset"]
        target["hookXrefs"].append(hook)

    document = {
        "schema": "odebug-ida-evidence-v2",
        "format": "odebug-ida-selectors-v2",
        "input": str(input_path),
        "inputSha256": sha256_file(input_path),
        "imageBase": ea_text(image_base),
        "functionCount": len(functions),
        "selectorCount": len(methods),
        "methodCount": len(methods),
        "classes": sorted(classes),
        "methods": methods,
        "selectors": methods,
        "hookXrefs": hook_xrefs,
        "strings": strings,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"exported {len(methods)} Objective-C methods to {args.out}")
    return 0


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Scan an Objective-C replica source tree for implemented selectors and hooks."""

from __future__ import annotations

import argparse
import fnmatch
import json
import re
from pathlib import Path
from typing import Any


METHOD_RE = re.compile(r"^\s*([+-])\s*\(([^)]*)\)\s*(.+)$")
CLASS_RE = re.compile(r"@(interface|implementation)\s+([A-Za-z_][A-Za-z0-9_]*)")
CLASS_CONTEXT_RE = re.compile(
    r"^\s*@(interface|implementation)\s+([A-Za-z_][A-Za-z0-9_]*)"
    r"\s*(?:\(\s*([^)]*)\s*\))?"
)
HOOK_RE = re.compile(r"^\s*%hook\s+([A-Za-z_][A-Za-z0-9_]*)")
END_RE = re.compile(r"^\s*%end\b")
PROPERTY_RE = re.compile(r"^\s*@property\b")
IMPLEMENTATION_RE = re.compile(
    r"^\s*@implementation\s+([A-Za-z_][A-Za-z0-9_]*)"
)
GETTER_ATTR_RE = re.compile(r"\bgetter\s*=\s*([A-Za-z_][A-Za-z0-9_]*)")
SETTER_ATTR_RE = re.compile(r"\bsetter\s*=\s*([A-Za-z_][A-Za-z0-9_]*:)")
PROPERTY_NAME_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*$")
BLOCK_PROPERTY_NAME_RE = re.compile(r"\(\s*\^\s*([A-Za-z_][A-Za-z0-9_]*)\s*\)")
SELECTOR_PART_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:")
HOOK_CALL_RE = re.compile(
    r"(?:MSHookMessageEx|class_getInstanceMethod|class_getClassMethod)\s*\(([^,]+),\s*@selector\(([^)]+)\)"
)
CLASS_EXPR_RE = re.compile(r'(?:NSClassFromString\s*\(\s*)?@"([^"]+)"')
DEFAULT_EXCLUDES = (
    ".theos",
    "packages",
    "ReferencePackage",
    "Package",
    "Tests",
    "tests",
    "docs",
    "analysis",
    "Evidence",
    "build",
    ".build",
    "DerivedData",
)


def selector_from_signature(signature: str) -> str:
    signature = signature.split("{", 1)[0].split(";", 1)[0].strip()
    parts = SELECTOR_PART_RE.findall(signature)
    if parts:
        return "".join(f"{part}:" for part in parts)
    match = re.match(r"([A-Za-z_][A-Za-z0-9_]*)", signature)
    return match.group(1) if match else ""


def evidence_near(lines: list[str], index: int) -> str | None:
    for lookback in range(0, 4):
        if index - lookback < 0:
            break
        line = lines[index - lookback]
        if "evidence:" in line:
            return line.strip()
    return None


def joined_method_signature(lines: list[str], index: int) -> str:
    declaration = lines[index]
    cursor = index
    while (
        "{" not in declaration
        and ";" not in declaration
        and cursor + 1 < len(lines)
    ):
        cursor += 1
        continuation = lines[cursor].strip()
        if continuation.startswith("//"):
            continue
        declaration += " " + continuation
    return declaration


def scan_file(path: Path) -> list[dict[str, Any]]:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []
    methods: list[dict[str, Any]] = []
    current_class: str | None = None
    hook_class: str | None = None
    for index, line in enumerate(lines):
        class_match = CLASS_RE.search(line)
        if class_match:
            current_class = class_match.group(2)
        hook_match = HOOK_RE.search(line)
        if hook_match:
            hook_class = hook_match.group(1)
            current_class = hook_class
        if END_RE.search(line):
            hook_class = None
            current_class = None
            continue

        method_match = METHOD_RE.match(line)
        if method_match and current_class:
            kind, return_type, _ = method_match.groups()
            signature = joined_method_signature(lines, index)
            signature = re.sub(r"^\s*[+-]\s*\([^)]*\)\s*", "", signature)
            selector = selector_from_signature(signature)
            if selector:
                methods.append(
                    {
                        "class": current_class,
                        "selector": selector,
                        "kind": "class" if kind == "+" else "instance",
                        "returnType": return_type.strip(),
                        "file": str(path),
                        "line": index + 1,
                        "hookMode": "hook" if hook_class else "source",
                        "evidence": evidence_near(lines, index),
                    }
                )

        for call_match in HOOK_CALL_RE.finditer(line):
            class_expression, selector = call_match.groups()
            class_match2 = CLASS_EXPR_RE.search(class_expression)
            if not class_match2:
                continue
            methods.append(
                {
                    "class": class_match2.group(1),
                    "selector": selector,
                    "kind": "instance",
                    "returnType": "",
                    "file": str(path),
                    "line": index + 1,
                    "hookMode": "runtime-hook",
                    "evidence": evidence_near(lines, index),
                }
            )
    return methods


def implemented_classes(paths: list[Path]) -> set[str]:
    result = set()
    for path in paths:
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            match = IMPLEMENTATION_RE.match(line)
            if match:
                result.add(match.group(1))
    return result


def scan_properties(path: Path, classes: set[str]) -> list[dict[str, Any]]:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []
    methods = []
    current_class = None
    current_context = None
    current_category = None
    index = 0
    while index < len(lines):
        line = lines[index]
        class_match = CLASS_CONTEXT_RE.match(line)
        if class_match:
            current_context, current_class, current_category = class_match.groups()
            if current_context != "interface":
                current_class = None
            index += 1
            continue
        if re.match(r"^\s*@end\b", line):
            current_class = None
            current_context = None
            current_category = None
            index += 1
            continue
        if (
            current_class not in classes
            or current_context != "interface"
            or current_category not in (None, "")
            or not PROPERTY_RE.match(line)
        ):
            index += 1
            continue

        start_index = index
        declaration = line
        while ";" not in declaration and index + 1 < len(lines):
            index += 1
            declaration += " " + lines[index].strip()
        declaration = declaration.split(";", 1)[0]
        match = re.match(
            r"\s*@property\s*(?:\((.*?)\))?\s*(.+)$",
            declaration,
        )
        if not match:
            index += 1
            continue
        attributes = match.group(1) or ""
        body = match.group(2).strip()
        block_name = BLOCK_PROPERTY_NAME_RE.search(body)
        name_match = PROPERTY_NAME_RE.search(body)
        property_name = (
            block_name.group(1) if block_name
            else name_match.group(1) if name_match
            else ""
        )
        if not property_name:
            index += 1
            continue
        getter_match = GETTER_ATTR_RE.search(attributes)
        setter_match = SETTER_ATTR_RE.search(attributes)
        getter = getter_match.group(1) if getter_match else property_name
        setter = (
            setter_match.group(1)
            if setter_match
            else f"set{property_name[:1].upper()}{property_name[1:]}:"
        )
        kind = "class" if re.search(r"\bclass\b", attributes) else "instance"
        evidence = evidence_near(lines, start_index)
        methods.append(
            {
                "class": current_class,
                "selector": getter,
                "kind": kind,
                "returnType": "",
                "file": str(path),
                "line": start_index + 1,
                "hookMode": "property-synthesized",
                "evidence": evidence,
            }
        )
        if not re.search(r"\breadonly\b", attributes):
            methods.append(
                {
                    "class": current_class,
                    "selector": setter,
                    "kind": kind,
                    "returnType": "void",
                    "file": str(path),
                    "line": start_index + 1,
                    "hookMode": "property-synthesized",
                    "evidence": evidence,
                }
            )
        index += 1
    return methods


def is_excluded(path: Path, root: Path, patterns: list[str]) -> bool:
    try:
        relative = path.relative_to(root)
    except ValueError:
        relative = path
    text = relative.as_posix()
    return any(
        any(fnmatch.fnmatch(part, pattern) for part in relative.parts)
        or fnmatch.fnmatch(text, pattern)
        for pattern in patterns
    )


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument(
        "--extensions",
        default=".m,.mm,.xm",
        help="comma-separated source extensions",
    )
    parser.add_argument(
        "--exclude",
        action="append",
        default=[],
        help="additional glob/name exclusion",
    )
    parser.add_argument(
        "--strip-suffix",
        action="append",
        default=[],
        help="strip a replica class suffix before comparison; repeatable",
    )
    parser.add_argument(
        "--map",
        action="append",
        default=[],
        metavar="ORIGINAL=REPLICA",
        help="explicitly map a declared replica class to its original class",
    )
    parser.add_argument(
        "--map-file",
        type=Path,
        help="JSON class map: maps/object or pairs/original+replica entries",
    )
    args = parser.parse_args()
    extensions = {
        item if item.startswith(".") else "." + item
        for item in args.extensions.split(",")
        if item
    }
    exclusions = list(DEFAULT_EXCLUDES) + args.exclude
    all_candidates = (
        [args.source]
        if args.source.is_file()
        else sorted(path for path in args.source.rglob("*") if path.suffix in extensions)
    )
    files = [
        path for path in all_candidates
        if not is_excluded(path, args.source if args.source.is_dir() else args.source.parent, exclusions)
    ]
    property_candidates = (
        [args.source]
        if args.source.is_file() and args.source.suffix in {*extensions, ".h"}
        else [
            path for path in args.source.rglob("*")
            if path.suffix in {*extensions, ".h"}
        ] if args.source.is_dir()
        else []
    )
    property_files = [
        path for path in property_candidates
        if not is_excluded(path, args.source if args.source.is_dir() else args.source.parent, exclusions)
    ]
    explicit_methods: list[dict[str, Any]] = []
    explicit_map = {}
    mappings = list(args.map)
    if args.map_file:
        class_map = json.loads(args.map_file.read_text(encoding="utf-8"))
        values = class_map.get("maps") or class_map.get("pairs") or {}
        if isinstance(values, dict):
            mappings.extend(f"{original}={replica}" for original, replica in values.items())
        elif isinstance(values, list):
            for item in values:
                if not isinstance(item, dict):
                    parser.error("map-file pairs must contain objects")
                original = item.get("original")
                replica = item.get("replica") or item.get("declaredClass")
                if not original or not replica:
                    parser.error("map-file pair needs original and replica")
                mappings.append(f"{original}={replica}")
        else:
            parser.error("map-file maps/pairs must be an object or array")
    for mapping in mappings:
        if "=" not in mapping:
            parser.error(f"invalid --map: {mapping}")
        original, replica = mapping.split("=", 1)
        previous = explicit_map.get(replica)
        if previous and previous != original:
            parser.error(f"conflicting maps for {replica}: {previous} / {original}")
        explicit_map[replica] = original

    def mapped_class(class_name: str) -> str:
        if class_name in explicit_map:
            return explicit_map[class_name]
        for suffix in args.strip_suffix:
            if suffix and class_name.endswith(suffix) and len(class_name) > len(suffix):
                return class_name[:-len(suffix)]
        return class_name

    seen = set()
    for path in files:
        for method in scan_file(path):
            explicit_methods.append(method)
            method["declaredClass"] = method["class"]
            method["class"] = mapped_class(method["class"])
            key = (
                method["class"],
                method["selector"],
                method["kind"],
                method["file"],
                method["line"],
            )
            if key in seen:
                continue
            seen.add(key)
    classes_with_implementations = implemented_classes(files)
    explicit_keys = {
        (
            mapped_class(method["class"]),
            method["selector"],
            method["kind"],
        )
        for method in explicit_methods
    }
    methods = list(explicit_methods)
    seen = {
        (
            mapped_class(method["class"]),
            method["selector"],
            method["kind"],
            method["file"],
            method["line"],
        )
        for method in explicit_methods
    }
    for path in property_files:
        for method in scan_properties(path, classes_with_implementations):
            method["declaredClass"] = method["class"]
            method["class"] = mapped_class(method["class"])
            key = (method["class"], method["selector"], method["kind"])
            if key in explicit_keys:
                continue
            unique = (*key, method["file"], method["line"])
            if unique in seen:
                continue
            seen.add(unique)
            methods.append(method)
    classes = sorted({method["class"] for method in methods})
    document = {
        "schema": "odebug-replica-source-v1",
        "sourceRoot": str(args.source.resolve()),
        "fileCount": len(files),
        "propertyFileCount": len(property_files),
        "excludedCount": len(all_candidates) - len(files),
        "extensions": sorted(extensions),
        "excludePatterns": exclusions,
        "stripSuffixes": args.strip_suffix,
        "classMap": explicit_map,
        "classCount": len(classes),
        "methodCount": len(methods),
        "classes": classes,
        "methods": methods,
        "selectors": methods,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(document, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(f"scanned {len(methods)} Objective-C methods in {len(files)} files -> {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

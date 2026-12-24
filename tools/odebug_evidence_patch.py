#!/usr/bin/env python3
"""Generate or apply traceable IDA evidence comments for replica source methods."""

from __future__ import annotations

import argparse
import difflib
import json
import os
import re
from pathlib import Path


OFFSET_RE = re.compile(r"ida[:=]\s*(0x[0-9A-Fa-f]+)")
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


def load_methods(path: Path) -> dict[tuple[str, str], dict]:
    document = json.loads(path.read_text(encoding="utf-8"))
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


def resolve_patch_root(
    source_path: Path,
    methods: dict[tuple[str, str], dict],
    override: Path | None,
) -> Path:
    if override:
        return override.resolve()
    document = json.loads(source_path.read_text(encoding="utf-8"))
    source_root = document.get("sourceRoot")
    if source_root:
        return Path(source_root).resolve()
    files = [
        str(Path(method["file"]).resolve())
        for method in methods.values()
        if method.get("file")
    ]
    if not files:
        return Path.cwd().resolve()
    common = Path(os.path.commonpath(files))
    return common.parent if common in {Path(file).resolve() for file in files} else common


def git_patch_path(path: Path, root: Path, prefix: str) -> str:
    try:
        relative = path.resolve().relative_to(root)
    except ValueError as error:
        raise ValueError(f"source file is outside patch root {root}: {path}") from error
    return f"{prefix}/{relative.as_posix()}"


def is_trivial_synthesized_accessor(method: dict, original: dict) -> bool:
    if method.get("hookMode") != "property-synthesized":
        return False
    if original.get("hookXrefs") or original.get("referencedStrings"):
        return False
    callees = original.get("callees") or []
    return all(callee in TRIVIAL_ACCESSOR_CALLEES for callee in callees)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ida", type=Path, required=True)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--patch", type=Path, required=True)
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument(
        "--patch-root",
        type=Path,
        help="root used for a/ and b/ paths; defaults to source evidence sourceRoot",
    )
    parser.add_argument("--apply", action="store_true")
    parser.add_argument(
        "--only-required",
        action="store_true",
        help="only annotate hooks, layout/constant and string-dependent methods",
    )
    args = parser.parse_args()
    ida = load_methods(args.ida)
    source = load_methods(args.source)
    patch_root = resolve_patch_root(args.source, source, args.patch_root)
    edits: dict[Path, list[tuple[int, str]]] = {}
    records = []
    for key, method in source.items():
        original = ida.get(key)
        if not original or not original.get("idaOffset"):
            continue
        if method.get("hookMode") == "property-synthesized":
            continue
        requires_evidence = (
            method.get("hookMode") in ("hook", "runtime-hook")
            or bool(original.get("hookXrefs"))
            or bool(original.get("referencedStrings"))
            or (
                bool(original.get("layoutCandidates"))
                and not is_trivial_synthesized_accessor(method, original)
            )
        )
        if args.only_required and not requires_evidence:
            continue
        if OFFSET_RE.search(method.get("evidence") or ""):
            continue
        file_value = method.get("file")
        line_value = method.get("line")
        if not file_value or not line_value:
            continue
        path = Path(file_value)
        method_sign = "+" if method.get("kind") == "class" else "-"
        comment = (
            f"// evidence: ida:{original['idaOffset']} "
            f"selector={method_sign}[{key[0]} {key[1]}]"
        )
        edits.setdefault(path, []).append((int(line_value) - 1, comment))
        records.append(
            {
                "class": key[0],
                "selector": key[1],
                "file": str(path),
                "line": int(line_value),
                "evidence": comment,
            }
        )

    patch_lines = []
    changed_files = []
    for path, file_edits in sorted(edits.items(), key=lambda item: str(item[0])):
        try:
            original_lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
        except OSError:
            continue
        updated = list(original_lines)
        for index, comment in sorted(file_edits, reverse=True):
            updated.insert(index, comment + "\n")
        patch_lines.extend(
            difflib.unified_diff(
                original_lines,
                updated,
                fromfile=git_patch_path(path, patch_root, "a"),
                tofile=git_patch_path(path, patch_root, "b"),
                lineterm="\n",
            )
        )
        if args.apply:
            temporary = path.with_suffix(path.suffix + ".odebug-tmp")
            temporary.write_text("".join(updated), encoding="utf-8")
            temporary.replace(path)
            changed_files.append(str(path))
    args.patch.parent.mkdir(parents=True, exist_ok=True)
    args.patch.write_text("".join(patch_lines), encoding="utf-8")
    report = {
        "schema": "odebug-evidence-patch-v1",
        "applied": args.apply,
        "recordCount": len(records),
        "patchRoot": str(patch_root),
        "changedFiles": changed_files,
        "records": records,
    }
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps({"records": len(records), "applied": args.apply}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

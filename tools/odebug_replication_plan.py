#!/usr/bin/env python3
"""Merge IDA and replica source evidence into an actionable replication plan."""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path
from typing import Any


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


def load_json(path: Path) -> dict[str, Any]:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"{path} root must be an object")
    return value


def entries(document: dict[str, Any]) -> list[dict[str, Any]]:
    values = document.get("methods")
    if not isinstance(values, list):
        values = document.get("selectors", [])
    return [value for value in values if isinstance(value, dict)]


def key(item: dict[str, Any]) -> tuple[str, str]:
    return str(item.get("class", "")).lstrip("+"), str(item.get("selector", ""))


def is_compiler_generated(item: dict[str, Any]) -> bool:
    selector = str(item.get("selector", ""))
    return selector.startswith(".cxx_") or selector in {
        "__deallocating__",
        "__destroy_helper_block_",
        "__copy_helper_block_",
    }


def is_trivial_synthesized_accessor(
    replica: dict[str, Any],
    original: dict[str, Any],
) -> bool:
    if replica.get("hookMode") != "property-synthesized":
        return False
    if original.get("hookXrefs") or original.get("referencedStrings"):
        return False
    callees = original.get("callees") or []
    return all(callee in TRIVIAL_ACCESSOR_CALLEES for callee in callees)


def collect_build_dependencies(directory: Path, source_root: Path) -> set[Path]:
    built = set()
    if not directory.exists():
        return built
    suffixes = {".m", ".mm", ".xm", ".h"}
    for dependency_file in directory.rglob("*.Td"):
        text = dependency_file.read_text(encoding="utf-8", errors="replace")
        text = text.replace("\\\n", " ")
        for token in re.findall(r"[^\s]+", text):
            candidate = Path(token.rstrip(":"))
            if candidate.suffix not in suffixes:
                continue
            if not candidate.is_absolute():
                candidate = source_root / candidate
            built.add(candidate.resolve())
    return built


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ida", type=Path, required=True)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--markdown", type=Path)
    parser.add_argument(
        "--built-dependencies-dir",
        type=Path,
        help="directory containing compiler .Td files; marks source as built",
    )
    args = parser.parse_args()

    ida = load_json(args.ida)
    source = load_json(args.source)
    source_root = Path(source.get("sourceRoot", ".")).resolve()
    built_paths = (
        collect_build_dependencies(args.built_dependencies_dir, source_root)
        if args.built_dependencies_dir
        else set()
    )
    ida_map = {
        key(item): item for item in entries(ida)
        if all(key(item)) and not is_compiler_generated(item)
    }
    source_map = {
        key(item): item for item in entries(source)
        if all(key(item)) and not is_compiler_generated(item)
    }
    all_keys = sorted(set(ida_map) | set(source_map))

    items = []
    for item_key in all_keys:
        original = ida_map.get(item_key, {})
        replica = source_map.get(item_key, {})
        implemented = bool(replica)
        in_ida = bool(original)
        hook_mode = replica.get("hookMode", "")
        replica_file = None
        if replica.get("file"):
            replica_file = Path(replica["file"])
            if not replica_file.is_absolute():
                replica_file = source_root / replica_file
            replica_file = replica_file.resolve()
        built = (
            replica_file in built_paths
            if args.built_dependencies_dir and replica_file
            else True
        )
        if implemented and not built:
            status = "source-not-built" if in_ida else "extra-source-not-built"
        elif implemented and hook_mode in ("hook", "runtime-hook"):
            status = "implemented-hook"
        elif implemented and in_ida:
            status = "implemented"
        elif implemented:
            status = "extra-in-source"
        else:
            status = "missing"

        needs_evidence = (
            implemented
            and in_ida
            and built
            and not replica.get("evidence")
            and not is_trivial_synthesized_accessor(replica, original)
            and (
                original.get("layoutCandidates")
                or original.get("referencedStrings")
                or hook_mode in ("hook", "runtime-hook")
            )
        )
        if needs_evidence:
            status = "needs-evidence"

        items.append(
            {
                "class": item_key[0],
                "selector": item_key[1],
                "status": status,
                "inIDA": in_ida,
                "implemented": implemented,
                "built": built,
                "hookMode": hook_mode or None,
                "idaOffset": original.get("idaOffset"),
                "address": original.get("address"),
                "typeEncoding": original.get("prototype") or original.get("typeEncoding"),
                "sourceFile": replica.get("file"),
                "sourceLine": replica.get("line"),
                "immediates": original.get("immediates", []),
                "referencedStrings": original.get("referencedStrings", []),
                "callees": original.get("callees", []),
            }
        )

    counts: dict[str, int] = {}
    for item in items:
        counts[item["status"]] = counts.get(item["status"], 0) + 1
    missing = [
        item for item in items
        if item["status"] in ("missing", "needs-evidence", "source-not-built")
    ]
    report = {
        "schema": "odebug-replication-plan-v1",
        "idaInput": str(args.ida),
        "sourceInput": str(args.source),
        "counts": counts,
        "workQueue": missing,
        "items": items,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )

    if args.markdown:
        lines = [
            "# ODebug Replication Plan",
            "",
            f"- IDA: `{args.ida}`",
            f"- Source: `{args.source}`",
            "",
            "## Counts",
            "",
        ]
        lines.extend(f"- `{status}`: {count}" for status, count in sorted(counts.items()))
        class_counts: dict[str, int] = {}
        for item in missing:
            class_counts[item["class"]] = class_counts.get(item["class"], 0) + 1
        lines.extend(["", "## Work Queue by Class", ""])
        for class_name, count in sorted(
            class_counts.items(), key=lambda item: (-item[1], item[0])
        )[:40]:
            lines.append(f"- `{class_name}`: {count}")
        lines.extend(["", "## First 100 Work Items", ""])
        for item in missing[:100]:
            lines.append(
                f"- `{item['class']}` `{item['selector']}` — "
                f"**{item['status']}**"
                + (f" at `{item['idaOffset']}`" if item.get("idaOffset") else "")
            )
        args.markdown.parent.mkdir(parents=True, exist_ok=True)
        args.markdown.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(json.dumps({"counts": counts, "workQueue": len(missing)}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

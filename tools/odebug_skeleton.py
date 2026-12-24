#!/usr/bin/env python3
"""Generate traceable Objective-C replica skeletons from IDA evidence."""

from __future__ import annotations

import argparse
import json
import re
from collections import defaultdict
from pathlib import Path


def safe_identifier(name: str) -> str:
    return re.sub(r"[^A-Za-z0-9_]", "_", name)


def stub_signature(selector: str, kind: str) -> str:
    sign = "+" if kind == "class" else "-"
    parts = selector.split(":")
    if selector.endswith(":"):
        parameters = [
            f"{part or 'arg'}: (id){part or 'arg'}"
            for part in parts[:-1]
        ]
        return f"{sign} (void)" + " ".join(parameters)
    return f"{sign} (void){selector}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ida", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    document = json.loads(args.ida.read_text(encoding="utf-8"))
    methods = document.get("methods", document.get("selectors", []))
    grouped = defaultdict(list)
    for method in methods if isinstance(methods, list) else []:
        if not isinstance(method, dict) or not method.get("class") or not method.get("selector"):
            continue
        selector = str(method["selector"])
        if selector.startswith(".cxx_") or selector in {
            "__deallocating__",
            "__destroy_helper_block_",
            "__copy_helper_block_",
        }:
            continue
        grouped[str(method["class"]).lstrip("+")].append(method)

    headers = args.out / "Headers"
    sources = args.out / "Sources"
    headers.mkdir(parents=True, exist_ok=True)
    sources.mkdir(parents=True, exist_ok=True)
    for class_name, class_methods in sorted(grouped.items()):
        identifier = safe_identifier(class_name)
        header_path = headers / f"{identifier}.h"
        source_path = sources / f"{identifier}.m"
        header = [
            "#import <Foundation/Foundation.h>",
            "",
            f"@interface {class_name} : NSObject",
        ]
        implementation = [
            f'#import "{identifier}.h"',
            "",
            f"@implementation {class_name}",
            "",
        ]
        for method in sorted(class_methods, key=lambda value: value["selector"]):
            header.append(
                stub_signature(method["selector"], method.get("kind", "instance")) + ";"
            )
            implementation.extend(
                [
                    f"// evidence: ida:{method.get('idaOffset', 'unknown')} "
                    f"selector={method['selector']}",
                    f"// prototype: {method.get('prototype', '')}",
                    stub_signature(method["selector"], method.get("kind", "instance"))
                    + " {",
                    "    // TODO: port from IDA; keep behavior traceable.",
                    "}",
                    "",
                ]
            )
        header.extend(["@end", ""])
        implementation.extend(["@end", ""])
        header_path.write_text("\n".join(header), encoding="utf-8")
        source_path.write_text("\n".join(implementation), encoding="utf-8")

    hook_xrefs = document.get("hookXrefs", [])
    hook_lines = [
        "// Generated hook evidence. Port manually into the replica hook layer.",
        "",
    ]
    for item in hook_xrefs if isinstance(hook_xrefs, list) else []:
        hook_lines.append(
            f"// evidence: ida:{item.get('idaOffset')} api={item.get('api')} "
            f"function={item.get('functionName')}"
        )
    (args.out / "Hooks.evidence.txt").write_text("\n".join(hook_lines) + "\n", encoding="utf-8")
    (args.out / "README.md").write_text(
        "# Generated Replica Skeleton\n\n"
        "These files are traceable stubs, not original source. Implement only behavior "
        "supported by IDA evidence and replace each TODO with source logic.\n",
        encoding="utf-8",
    )
    print(f"generated {len(grouped)} classes under {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

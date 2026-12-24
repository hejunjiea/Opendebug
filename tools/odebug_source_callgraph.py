#!/usr/bin/env python3
"""Extract a lightweight Objective-C call graph from source evidence."""

from __future__ import annotations

import argparse
import json
import re
from collections import defaultdict
from pathlib import Path


MSG_RE = re.compile(r"\[\s*([A-Za-z0-9_.\->]+)\s+([^\]]+)\]")
NESTED_MSG_RE = re.compile(
    r"\[\[\s*([A-Za-z0-9_.\->]+)\s+[A-Za-z_][A-Za-z0-9_]*(?::[^\]]*)?\]\s+([^\]]+)\]"
)
KEYWORD_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:")
IDENTIFIER_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)")


def selector_from_message(message: str) -> str:
    keywords = KEYWORD_RE.findall(message)
    if keywords:
        return "".join(f"{keyword}:" for keyword in keywords)
    match = IDENTIFIER_RE.match(message.strip())
    return match.group(1) if match else ""


def method_blocks(lines: list[str], methods: list[dict]) -> dict[int, tuple[int, int]]:
    starts = sorted(
        (int(method["line"]) - 1, index)
        for index, method in enumerate(methods)
        if method.get("line")
    )
    blocks = {}
    for position, (start, method_index) in enumerate(starts):
        next_start = starts[position + 1][0] if position + 1 < len(starts) else len(lines)
        depth = 0
        seen_brace = False
        end = next_start
        for line_index in range(start, next_start):
            line = lines[line_index]
            depth += line.count("{")
            if "{" in line:
                seen_brace = True
            depth -= line.count("}")
            if seen_brace and depth <= 0:
                end = line_index + 1
                break
        blocks[method_index] = (start, end)
    return blocks


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    document = json.loads(args.source.read_text(encoding="utf-8"))
    methods = document.get("methods", [])
    by_file = defaultdict(list)
    for method in methods if isinstance(methods, list) else []:
        if isinstance(method, dict) and method.get("file"):
            by_file[Path(method["file"])].append(method)

    output_methods = []
    for file_path, file_methods in by_file.items():
        try:
            lines = file_path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        blocks = method_blocks(lines, file_methods)
        for index, method in enumerate(file_methods):
            start, end = blocks.get(index, (0, 0))
            calls = []
            seen = set()
            for line in lines[start:end]:
                for receiver, message in NESTED_MSG_RE.findall(line):
                    selector = selector_from_message(message)
                    if selector:
                        target = f"{receiver}|{selector}"
                        if target not in seen:
                            seen.add(target)
                            calls.append(target)
                for receiver, message in MSG_RE.findall(line):
                    selector = selector_from_message(message)
                    if not selector:
                        continue
                    if receiver in ("self", "super"):
                        target = f"{method.get('class')}|{selector}"
                    else:
                        target = f"{receiver}|{selector}"
                    if target not in seen:
                        seen.add(target)
                        calls.append(target)
            item = dict(method)
            item["calls"] = calls
            output_methods.append(item)
    report = {
        "schema": "odebug-source-callgraph-v1",
        "methodCount": len(output_methods),
        "edgeCount": sum(len(method.get("calls", [])) for method in output_methods),
        "methods": output_methods,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps({"methods": report["methodCount"], "edges": report["edgeCount"]}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

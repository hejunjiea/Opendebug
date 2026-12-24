#!/usr/bin/env python3
"""把原版 class-dump 头文件与 selector 映射表编成设备端可用的复刻索引。

用途：OpenDebug 的 `!idx` 命令在设备上按 类/selector 查原版声明、RVA 与是否已复刻，
并可用声明签名去核对运行时 ABI，避免重复复刻与无谓签名试错。

索引结构（odbg-recon-index-v1）：
{
  "schema": "odbg-recon-index-v1",
  "generatedAt": "...",
  "source": {"headers": "...", "selectorMap": "..."},
  "classes": {
    "TOJBClass012": {
      "methods": {
        "TOJBMETHOD054:swapPositionIfPossible:": {
          "encoding": "v@:BB", "returnType": "void",
          "argTypes": ["_Bool", "_Bool"],
          "rva": "0xAF8C0", "recon": true,
          "semantic": "swapPositionIfPossible", "file": "Sources/...m"
        }
      }
    }
  }
}
encoding 为空表示声明里含暂不支持的指针/未知结构，设备端会显示“未映射”。
"""

from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

SIMPLE_ENCODINGS = {
    "void": "v",
    "_Bool": "B",
    "BOOL": "B",
    "bool": "B",
    "id": "@",
    "Class": "#",
    "SEL": ":",
    "double": "d",
    "CGFloat": "d",
    "float": "f",
    "NSInteger": "q",
    "NSUInteger": "Q",
    "long": "q",
    "unsigned long": "Q",
    "long long": "q",
    "unsigned long long": "Q",
    "int": "i",
    "unsigned int": "I",
    "short": "s",
    "unsigned short": "S",
    "char": "c",
    "unsigned char": "C",
}

STRUCT_ENCODINGS = (
    ("CGRect", "{CGRect={CGPoint=dd}{CGSize=dd}}"),
    ("NSRect", "{CGRect={CGPoint=dd}{CGSize=dd}}"),
    ("CGPoint", "{CGPoint=dd}"),
    ("CGSize", "{CGSize=dd}"),
    ("UIEdgeInsets", "{UIEdgeInsets=dddd}"),
)


def normalize(text: str) -> str:
    return re.sub(r"\s+", " ", text.strip())


def encoding_for_type(text: str) -> str | None:
    """把声明里的类型文本映射成运行时编码；不确定就返回 None。"""
    raw = normalize(text)
    if raw in SIMPLE_ENCODINGS:
        return SIMPLE_ENCODINGS[raw]
    if "(" in raw and "^" in raw and ")" in raw:
        return "@?"  # block
    if raw.endswith("*"):
        base = raw[:-1].strip()
        # 对象指针（UIView * / NSString *）与 id 同寄存器；二级指针与 id* 出参不含在内
        if base.endswith("*"):
            return None
        if base in {"char", "unsigned char", "void", "id", "Class", "SEL"}:
            return None
        if base.startswith("const "):
            base = base[6:].strip()
        return "@"
    for name, encoding in STRUCT_ENCODINGS:
        if name in raw:
            return encoding
    return None


def _balanced(text: str, start: int, open_ch: str = "(", close_ch: str = ")") -> int:
    depth = 0
    for index in range(start, len(text)):
        if text[index] == open_ch:
            depth += 1
        elif text[index] == close_ch:
            depth -= 1
            if depth == 0:
                return index
    return -1


def parse_method(declaration: str) -> dict | None:
    """解析一条实例/类方法声明，返回 selector/签名信息。"""
    text = declaration.strip()
    if not text.startswith(("-", "+")) or "(" not in text:
        return None
    text = text[1:].lstrip()
    if not text.startswith("("):
        return None
    end = _balanced(text, 0)
    if end < 0:
        return None
    return_type = text[1:end].strip()
    rest = text[end + 1:].strip().rstrip(";").strip()
    if not rest or "..." in rest:
        return None

    labels: list[str] = []
    arg_types: list[str] = []
    index = 0
    while index < len(rest):
        colon = rest.find(":", index)
        if colon < 0:
            labels.append(rest[index:].strip())
            break
        labels.append(rest[index:colon].strip())
        after = colon + 1
        while after < len(rest) and rest[after] == " ":
            after += 1
        if after >= len(rest) or rest[after] != "(":
            return None
        type_end = _balanced(rest, after)
        if type_end < 0:
            return None
        arg_types.append(rest[after + 1:type_end].strip())
        # 跳过参数名与空白，下一个 label 开始
        index = type_end + 1
        while index < len(rest) and rest[index] != " ":
            index += 1
        while index < len(rest) and rest[index] == " ":
            index += 1
    if not labels:
        return None

    selector = ":".join(labels) + (":" if arg_types else "")
    arg_encodings = [encoding_for_type(arg) for arg in arg_types]
    return_encoding = encoding_for_type(return_type)
    if return_encoding is None or any(item is None for item in arg_encodings):
        encoding = None
    else:
        encoding = return_encoding + "@:" + "".join(arg_encodings)
    return {
        "selector": selector,
        "encoding": encoding,
        "returnType": normalize(return_type),
        "argTypes": [normalize(item) for item in arg_types],
    }


def parse_header(path: Path) -> tuple[str | None, list[dict]]:
    class_name = None
    methods: list[dict] = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        stripped = line.strip()
        if class_name is None:
            match = re.match(r"@interface\s+(\w+)", stripped)
            if match:
                class_name = match.group(1)
            continue
        parsed = parse_method(stripped)
        if parsed:
            methods.append(parsed)
    return class_name, methods


def load_selector_map(path: Path) -> dict[str, dict]:
    """selector-map.md：| 文件 | 语义名 | 原 selector | 地址 |"""
    mapping: dict[str, dict] = {}
    if not path.is_file():
        return mapping
    row_re = re.compile(r"^\|\s*`([^`]+)`\s*\|\s*`([^`]+)`\s*\|\s*`([^`]+)`\s*\|\s*`([^`]+)`\s*\|")
    for line in path.read_text(encoding="utf-8").splitlines():
        match = row_re.match(line.strip())
        if not match:
            continue
        source_file, semantic, selector_text, rva = match.groups()
        inner = re.search(r"\[(\w+)\s+([^\]]+)\]", selector_text)
        if not inner:
            continue
        class_name, selector = inner.group(1), inner.group(2).strip()
        key = f"{class_name}|{selector}"
        mapping[key] = {
            "rva": rva,
            "semantic": semantic,
            "file": source_file,
        }
    return mapping


def load_source_texts(sources: Path) -> list[tuple[str, str]]:
    """把复刻源码读成 (相对路径, 文本) 列表，用于判断“代码里已经用到该 selector”。"""
    if sources is None or not sources.is_dir():
        return []
    texts: list[tuple[str, str]] = []
    for path in sorted(sources.rglob("*")):
        if path.suffix not in {".m", ".h", ".c", ".mm", ".xm"} or not path.is_file():
            continue
        try:
            texts.append((str(path.relative_to(sources)), path.read_text(encoding="utf-8", errors="replace")))
        except OSError:
            continue
    return texts


def build(headers: Path, selector_map: Path, sources: Path | None = None) -> dict:
    mapping = load_selector_map(selector_map)
    source_texts = load_source_texts(sources)
    classes: dict[str, dict] = {}
    for header in sorted(headers.rglob("*.h")):
        class_name, methods = parse_header(header)
        if not class_name:
            continue
        entry = classes.setdefault(class_name, {"methods": {}})
        for method in methods:
            selector = method["selector"]
            record = {
                "encoding": method["encoding"],
                "returnType": method["returnType"],
                "argTypes": method["argTypes"],
                "rva": None,
                "recon": False,
                "semantic": None,
                "file": None,
                "uses": [],
            }
            hit = mapping.get(f"{class_name}|{selector}")
            if hit:
                record.update(rva=hit["rva"], recon=True,
                              semantic=hit["semantic"], file=hit["file"])
            if source_texts:
                labels = [part for part in selector.split(":") if part]
                head = labels[0]
                tail = labels[-1] if len(labels) > 1 else None
                hits = []
                for name, text in source_texts:
                    if head not in text:
                        continue
                    if tail is not None and tail not in text:
                        continue
                    hits.append(name)
                record["uses"] = hits[:3]
            entry["methods"][selector] = record
    return {
        "schema": "odbg-recon-index-v1",
        "source": {"headers": str(headers), "selectorMap": str(selector_map)},
        "classes": classes,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--headers", required=True, type=Path)
    parser.add_argument("--selector-map", required=True, type=Path)
    parser.add_argument("--sources", type=Path, default=None,
                        help="复刻源码目录（可选）；命中会在索引里记 uses，避免重复复刻")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()

    index = build(args.headers, args.selector_map, args.sources)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(index, ensure_ascii=False, separators=(",", ":")) + "\n")
    classes = index["classes"]
    methods = sum(len(item["methods"]) for item in classes.values())
    encodings = sum(1 for item in classes.values() for m in item["methods"].values() if m["encoding"])
    recon = sum(1 for item in classes.values() for m in item["methods"].values() if m["recon"])
    used = sum(1 for item in classes.values() for m in item["methods"].values() if m.get("uses"))
    print(f"classes={len(classes)} methods={methods} encoding={encodings} recon={recon} uses={used} "
          f"bytes={args.out.stat().st_size}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

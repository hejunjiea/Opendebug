#!/usr/bin/env python3
"""离线扫描 OD_CAPABILITY / OD_LEGACY：查重、查说明、查 JSON、查处理函数。"""

import ast
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def strip_comments(text: str) -> str:
    """去掉 C/ObjC 注释但保留字符串与行号。"""
    out = []
    i = 0
    in_string = False
    escaped = False
    n = len(text)
    while i < n:
        c = text[i]
        if in_string:
            out.append(c)
            if escaped:
                escaped = False
            elif c == "\\":
                escaped = True
            elif c == '"':
                in_string = False
            i += 1
            continue
        if c == '"':
            in_string = True
            out.append(c)
            i += 1
            continue
        if text.startswith("//", i):
            while i < n and text[i] != "\n":
                i += 1
            continue
        if text.startswith("/*", i):
            i += 2
            while i < n and not text.startswith("*/", i):
                if text[i] == "\n":
                    out.append("\n")
                i += 1
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def find_invocations(text: str, macro: str):
    """产出 (起始偏移, 结束偏移, 行号, 顶层参数列表)。"""
    pattern = re.compile(r"\b" + re.escape(macro) + r"\s*\(")
    for match in pattern.finditer(text):
        i = match.end()
        depth = 1
        in_string = False
        escaped = False
        arg_start = i
        args = []
        while i < len(text) and depth > 0:
            c = text[i]
            if in_string:
                if escaped:
                    escaped = False
                elif c == "\\":
                    escaped = True
                elif c == '"':
                    in_string = False
            else:
                if c == '"':
                    in_string = True
                elif c in "([{":
                    depth += 1
                elif c in ")]}":
                    depth -= 1
                    if depth == 0:
                        args.append(text[arg_start:i].strip())
                        break
                elif c == "," and depth == 1:
                    args.append(text[arg_start:i].strip())
                    arg_start = i + 1
            i += 1
        if depth == 0:
            line = text.count("\n", 0, match.start()) + 1
            yield match.start(), i + 1, line, args


def decode_string(expr: str):
    """解析简单的 @"..." / "..." 字符串字面量，其他形式返回 None。"""
    expr = expr.strip()
    if expr.startswith("@"):
        expr = expr[1:].strip()
    if not (expr.startswith('"') and expr.endswith('"')):
        return None
    try:
        value = ast.literal_eval(expr)
    except (SyntaxError, ValueError):
        return None
    return value if isinstance(value, str) else None


def decode_schema(expr: str):
    expr = expr.strip()
    wrapped = re.fullmatch(r"OD_SCHEMA\s*\((.*)\)", expr, re.S)
    if wrapped:
        expr = wrapped.group(1).strip()
    return decode_string(expr)


def handler_defined(text_without_invocations: str, name: str) -> bool:
    pattern = re.compile(
        r"(?:static\s+)?(?:ODResult|NSString)\s*\*\s*"
        + re.escape(name)
        + r"\s*\([^;{}]*\)\s*\{",
        re.S,
    )
    return pattern.search(text_without_invocations) is not None


def scan_sources(sources):
    """sources: [(显示路径, 文本)]；返回错误列表（字符串）。"""
    errors = []
    seen_capabilities = {}
    seen_legacy = {}
    for display_path, raw in sources:
        text = strip_comments(raw)
        invocations = []
        for macro in ("OD_CAPABILITY", "OD_LEGACY"):
            for start, end, line, args in find_invocations(text, macro):
                invocations.append((start, end, line, macro, args))
        remaining = list(text)
        for start, end, _, _, _ in invocations:
            for idx in range(start, end):
                if remaining[idx] != "\n":
                    remaining[idx] = " "
        remaining = "".join(remaining)

        for _, _, line, macro, args in invocations:
            where = f"{display_path}:{line}"
            if macro == "OD_CAPABILITY":
                if len(args) != 5:
                    errors.append(f"{where}: OD_CAPABILITY 需要 5 个参数，实际 {len(args)} 个")
                    continue
                tool = decode_string(args[0])
                summary = decode_string(args[2])
                schema_text = decode_schema(args[3])
                handler = args[4].strip()
                if not tool:
                    errors.append(f"{where}: 工具名必须是非空字符串字面量")
                else:
                    if tool in seen_capabilities:
                        errors.append(f"{where}: 工具名重复 {tool}（首次 {seen_capabilities[tool]}）")
                    else:
                        seen_capabilities[tool] = where
                if not summary or not summary.strip():
                    errors.append(f"{where}: 中文说明为空")
                if not schema_text:
                    errors.append(f"{where}: 参数结构必须是 OD_SCHEMA(@\"...\") 或字符串字面量")
                else:
                    try:
                        schema = json.loads(schema_text)
                    except json.JSONDecodeError as exc:
                        errors.append(f"{where}: 参数结构不是合法 JSON：{exc.msg}")
                    else:
                        if not isinstance(schema, dict):
                            errors.append(f"{where}: 参数结构根必须是 JSON 对象")
                        elif schema.get("type") != "object" and not (
                            isinstance(schema.get("type"), list) and "object" in schema["type"]
                        ):
                            errors.append(f"{where}: 参数结构根类型必须是 object")
                if not re.fullmatch(r"[A-Za-z_]\w*", handler):
                    errors.append(f"{where}: 处理函数必须是同文件函数名")
                elif not handler_defined(remaining, handler):
                    errors.append(f"{where}: 找不到处理函数 {handler}")
            else:
                if len(args) != 2:
                    errors.append(f"{where}: OD_LEGACY 需要 2 个参数，实际 {len(args)} 个")
                    continue
                command = decode_string(args[0])
                parser = args[1].strip()
                if not command:
                    errors.append(f"{where}: 旧命令必须是非空字符串字面量")
                else:
                    if command in seen_legacy:
                        errors.append(f"{where}: 旧命令重复 {command}（首次 {seen_legacy[command]}）")
                    else:
                        seen_legacy[command] = where
                if not re.fullmatch(r"[A-Za-z_]\w*", parser):
                    errors.append(f"{where}: 旧命令解析函数必须是同文件函数名")
                elif not handler_defined(remaining, parser):
                    errors.append(f"{where}: 找不到旧命令解析函数 {parser}")
    return errors


def repository_sources():
    sources = []
    for path in sorted((ROOT / "src").rglob("*")):
        if path.suffix in (".m", ".mm", ".xm") and path.is_file():
            sources.append((str(path.relative_to(ROOT)), path.read_text(encoding="utf-8")))
    return sources


class CapabilityRegistrySourceTests(unittest.TestCase):
    def test_repository_registrations_are_valid(self):
        errors = scan_sources(repository_sources())
        self.assertEqual([], errors, "\n".join(errors))

    def test_templates_are_valid(self):
        sources = []
        for name in ("plugin.m", "daemon.m"):
            path = ROOT / "docs" / "templates" / name
            sources.append((str(path.relative_to(ROOT)), path.read_text(encoding="utf-8")))
        self.assertEqual([], scan_sources(sources))

    def test_scanner_catches_problems(self):
        sample = r'''
        #import "ODCapability.h"
        static ODResult *ODGood(NSDictionary<NSString *, id> *params, ODRequest *req) {
            (void)params; (void)req; return [ODResult ok];
        }
        // OD_CAPABILITY(@"ignored_comment", OD_RISK_VIEW, @"x", OD_SCHEMA(@"bad"), ODMissing)
        OD_CAPABILITY(@"dup", OD_RISK_VIEW, @"正常", OD_SCHEMA(@"{\"type\":\"object\"}"), ODGood)
        OD_CAPABILITY(@"dup", OD_RISK_CONTROL, @"  ", OD_SCHEMA(@"{\"type\":\"array\"}"), ODMissing)
        OD_CAPABILITY(@"bad_json", OD_RISK_VIEW, @"坏结构", OD_SCHEMA(@"{oops"), ODGood)
        OD_LEGACY(@"!dup", ODGood)
        OD_LEGACY(@"!dup", ODMissing)
        '''
        errors = scan_sources([("sample.m", sample)])
        joined = "\n".join(errors)
        self.assertIn("工具名重复 dup", joined)
        self.assertIn("中文说明为空", joined)
        self.assertIn("参数结构根类型必须是 object", joined)
        self.assertIn("参数结构不是合法 JSON", joined)
        self.assertIn("找不到处理函数 ODMissing", joined)
        self.assertIn("旧命令重复 !dup", joined)
        self.assertNotIn("ignored_comment", joined)


if __name__ == "__main__":
    unittest.main()

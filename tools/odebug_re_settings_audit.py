#!/usr/bin/env python3
"""Audit replica preference declarations against source consumers."""

from __future__ import annotations

import argparse
import ast
import json
import plistlib
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterator


SOURCE_SUFFIXES = {".h", ".m", ".mm", ".xm"}
DEFAULT_EXCLUDES = {
    ".git",
    ".theos",
    "build",
    "DerivedData",
    "Evidence",
    "Package",
    "packages",
    "ReferencePackage",
    "tests",
    "Tests",
}
VALID_ROLES = {"producer", "reader"
}
GETTER_CONTEXT_RE = re.compile(
    r"(?P<api>"
    r"objectForKey|objectForKeyedSubscript|stringForKey|arrayForKey|"
    r"dictionaryForKey|dataForKey|boolForKey|integerForKey|doubleForKey|"
    r"floatForKey|CFPreferences(?:CopyAppValue|CopyValue)"
    r")\s*(?::|\()\s*$"
)
PREFERENCE_RECEIVER_RE = re.compile(
    r"\[[^\]\n]*(?:defaults?|preferences?|prefs?|store|domain)[^\]\n]*"
    r"(?:objectForKey|objectForKeyedSubscript)\s*:\s*$",
    re.IGNORECASE,
)


@dataclass(frozen=True)
class StringLiteral:
    value: str
    path: Path
    line: int
    getter: bool
    spring: bool

    def reference(self) -> dict[str, Any]:
        return {
            "file": str(self.path),
            "line": self.line,
            "getter": self.getter,
            "spring": self.spring,
        }


def parse_source(value: str) -> tuple[str, Path]:
    if "=" not in value:
        raise argparse.ArgumentTypeError("source must be ROLE=PATH")
    role, raw_path = value.split("=", 1)
    role = role.strip().lower()
    if role not in VALID_ROLES:
        raise argparse.ArgumentTypeError(
            "source role must be one of: " + ", ".join(sorted(VALID_ROLES))
        )
    path = Path(raw_path).expanduser()
    if not path.exists():
        raise argparse.ArgumentTypeError(f"source path does not exist: {path}")
    return role, path.resolve()


def is_excluded(path: Path, root: Path) -> bool:
    try:
        parts = path.relative_to(root).parts
    except ValueError:
        parts = path.parts
    return any(part in DEFAULT_EXCLUDES for part in parts)


def source_files(source: Path) -> list[Path]:
    if source.is_file():
        return [source] if source.suffix in SOURCE_SUFFIXES else []
    return sorted(
        path
        for path in source.rglob("*")
        if path.suffix in SOURCE_SUFFIXES and not is_excluded(path, source)
    )


def decode_c_string(raw: str) -> str:
    try:
        return ast.literal_eval(f'"{raw}"')
    except (SyntaxError, ValueError):
        return raw


def is_preference_getter(context: str) -> bool:
    match = GETTER_CONTEXT_RE.search(context)
    if not match:
        return False
    api = match.group("api")
    if api in {"objectForKey", "objectForKeyedSubscript"}:
        return bool(PREFERENCE_RECEIVER_RE.search(context))
    return True


def is_spring_preference(context: str) -> bool:
    return bool(re.search(
        r"(?:SpringPreset|SpringParam|springPreset|springParam)\s*\(\s*$",
        context[-160:],
    ))


def string_literals(path: Path) -> list[StringLiteral]:
    text = path.read_text(encoding="utf-8", errors="replace")
    literals: list[StringLiteral] = []
    index = 0
    line = 1
    while index < len(text):
        char = text[index]
        following = text[index + 1] if index + 1 < len(text) else ""
        if char == "/" and following == "/":
            end = text.find("\n", index + 2)
            if end == -1:
                break
            line += 1
            index = end + 1
            continue
        if char == "/" and following == "*":
            end = text.find("*/", index + 2)
            if end == -1:
                break
            block = text[index:end + 2]
            line += block.count("\n")
            index = end + 2
            continue
        if char != '"':
            if char == "\n":
                line += 1
            index += 1
            continue

        start = index - 1 if index > 0 and text[index - 1] == "@" else index
        cursor = index + 1
        raw: list[str] = []
        escaped = False
        while cursor < len(text):
            current = text[cursor]
            if escaped:
                raw.append("\\")
                raw.append(current)
                escaped = False
            elif current == "\\":
                escaped = True
            elif current == '"':
                break
            else:
                raw.append(current)
                if current == "\n":
                    line += 1
            cursor += 1
        if cursor >= len(text):
            break
        context = text[max(0, start - 160):start].rstrip()
        literals.append(
            StringLiteral(
                value=decode_c_string("".join(raw)),
                path=path,
                line=line,
                getter=is_preference_getter(context),
                spring=is_spring_preference(context),
            )
        )
        index = cursor + 1
    return literals


def declared_keys(node: Any, plist: Path, path: tuple[str, ...] = ()) -> Iterator[dict[str, Any]]:
    if isinstance(node, dict):
        key = node.get("key")
        if isinstance(key, str) and key:
            yield {
                "key": key,
                "plist": str(plist),
                "path": ".".join(path) or "$",
            }
        for name, value in node.items():
            yield from declared_keys(value, plist, (*path, str(name)))
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from declared_keys(value, plist, (*path, f"[{index}]"))


def source_scan(sources: dict[str, list[Path]]) -> dict[str, list[StringLiteral]]:
    scanned: dict[str, list[StringLiteral]] = {}
    for role, roots in sources.items():
        values: list[StringLiteral] = []
        for root in roots:
            for path in source_files(root):
                values.extend(string_literals(path))
        scanned[role] = values
    return scanned


def load_profile(profile_path: Path, parser: argparse.ArgumentParser) -> dict[str, Any]:
    try:
        document = json.loads(profile_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        parser.error(f"cannot read profile {profile_path}: {error}")
    if not isinstance(document, dict):
        parser.error("profile root must be an object")
    schema = document.get("schema", "odebug-re-settings-profile-v1")
    if schema != "odebug-re-settings-profile-v1":
        parser.error(f"unsupported profile schema: {schema}")

    base = profile_path.parent

    def resolve(value: Any, label: str) -> Path:
        if not isinstance(value, str) or not value:
            parser.error(f"profile {label} must be a non-empty path")
        path = Path(value).expanduser()
        if not path.is_absolute():
            path = base / path
        path = path.resolve()
        if not path.exists():
            parser.error(f"profile path does not exist: {path}")
        return path

    raw_plists = document.get("plists", [])
    if not isinstance(raw_plists, list):
        parser.error("profile plists must be an array")
    raw_sources = document.get("sources", {})
    if not isinstance(raw_sources, dict):
        parser.error("profile sources must be an object")

    sources = []
    for role, values in raw_sources.items():
        role = str(role).lower()
        if role not in VALID_ROLES:
            parser.error(f"unsupported profile source role: {role}")
        if not isinstance(values, list):
            parser.error(f"profile source role {role} must be an array")
        for value in values:
            sources.append((role, resolve(value, f"sources.{role}")))

    raw_ui_only = document.get("uiOnlyKeys", {})
    if isinstance(raw_ui_only, list):
        ui_only_reasons = {
            value: ""
            for value in raw_ui_only
            if isinstance(value, str) and value
        }
    elif isinstance(raw_ui_only, dict):
        ui_only_reasons = {
            str(key): str(reason)
            for key, reason in raw_ui_only.items()
            if key
        }
    else:
        parser.error("profile uiOnlyKeys must be an array or object")

    expected_domains = document.get("expectedDomains", [])
    expected_notifications = document.get("expectedNotifications", [])
    for label, values in (
        ("expectedDomains", expected_domains),
        ("expectedNotifications", expected_notifications),
    ):
        if not isinstance(values, list) or not all(
            isinstance(value, str) and value for value in values
        ):
            parser.error(f"profile {label} must be an array of non-empty strings")

    return {
        "path": profile_path,
        "plists": [resolve(value, "plists") for value in raw_plists],
        "sources": sources,
        "expected_domains": expected_domains,
        "expected_notifications": expected_notifications,
        "ui_only_reasons": ui_only_reasons,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("plists", type=Path, nargs="*")
    parser.add_argument(
        "--profile",
        type=Path,
        help="JSON profile with relative plist/source paths and channel expectations",
    )
    parser.add_argument(
        "--source",
        action="append",
        default=[],
        type=parse_source,
        metavar="ROLE=PATH",
        help="producer or reader source tree; repeatable",
    )
    parser.add_argument(
        "--expect-domain",
        action="append",
        default=[],
        help="preference domain that both producer and reader must reference; repeatable",
    )
    parser.add_argument(
        "--expect-notification",
        action="append",
        default=[],
        help="Darwin notification that both producer and reader must reference; repeatable",
    )
    parser.add_argument(
        "--ui-only-key",
        action="append",
        default=[],
        help="declared key with source-backed settings-UI-only semantics; repeatable",
    )
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    profile = load_profile(args.profile.expanduser().resolve(), parser) if args.profile else None
    plist_paths = [path.expanduser().resolve() for path in args.plists]
    profile_sources: list[tuple[str, Path]] = []
    expected_domains = list(args.expect_domain)
    expected_notifications = list(args.expect_notification)
    ui_only_reasons: dict[str, str] = {}
    if profile:
        plist_paths.extend(profile["plists"])
        profile_sources.extend(profile["sources"])
        expected_domains.extend(profile["expected_domains"])
        expected_notifications.extend(profile["expected_notifications"])
        ui_only_reasons.update(profile["ui_only_reasons"])
    if not plist_paths:
        parser.error("at least one plist or a profile with plists is required")
    if not all(isinstance(value, str) and value for value in expected_domains):
        parser.error("expectedDomains must contain non-empty strings")
    if not all(isinstance(value, str) and value for value in expected_notifications):
        parser.error("expectedNotifications must contain non-empty strings")

    declarations: dict[str, list[dict[str, Any]]] = {}
    for plist in plist_paths:
        try:
            document = plistlib.loads(plist.read_bytes())
        except (OSError, plistlib.InvalidFileException) as error:
            parser.error(f"cannot read plist {plist}: {error}")
        for declaration in declared_keys(document, plist):
            declarations.setdefault(declaration["key"], []).append(declaration)

    sources: dict[str, list[Path]] = {"producer": [], "reader": []}
    for role, path in [*args.source, *profile_sources]:
        sources[role].append(path)
    scanned = source_scan(sources)
    ui_only_keys = {key for key in [*args.ui_only_key, *ui_only_reasons] if key}

    channel_mismatches: list[dict[str, Any]] = []
    expected_channels = [
        ("domain", name)
        for name in expected_domains
    ] + [
        ("notification", name)
        for name in expected_notifications
    ]
    for kind, name in expected_channels:
        producer_references = [
            literal.reference()
            for literal in scanned.get("producer", [])
            if literal.value == name
        ]
        reader_references = [
            literal.reference()
            for literal in scanned.get("reader", [])
            if literal.value == name
        ]
        if producer_references and reader_references:
            status = "CONSISTENT"
        elif producer_references:
            status = "WRITER_ONLY"
        elif reader_references:
            status = "READER_ONLY"
        else:
            status = "MISSING_BOTH"
        if status != "CONSISTENT":
            channel_mismatches.append(
                {
                    "kind": kind,
                    "name": name,
                    "status": status,
                    "producerReferences": producer_references,
                    "readerReferences": reader_references,
                }
            )

    runtime_only: set[str] = set()
    statuses: list[dict[str, Any]] = []
    for key in sorted(set(declarations) | {
        literal.value
        for literal in scanned.get("reader", [])
        if literal.getter
    }):
        producer_references = [
            literal.reference()
            for literal in scanned.get("producer", [])
            if literal.value == key
        ]
        reader_references = [
            literal.reference()
            for literal in scanned.get("reader", [])
            if literal.value == key
        ]
        derived_reader_references = []
        for suffix in (".mass", ".stiffness", ".damping"):
            if key.endswith(suffix):
                base = key[:-len(suffix)]
                derived_reader_references.extend(
                    literal.reference()
                    for literal in scanned.get("reader", [])
                    if literal.value == base and literal.spring
                )
                break
        if key in declarations:
            if reader_references or derived_reader_references:
                status = "WIRED"
            elif key in ui_only_keys:
                status = "UI_ONLY"
            else:
                status = "UNWIRED"
        else:
            status = "RUNTIME_ONLY"
            runtime_only.add(key)
        statuses.append(
            {
                "key": key,
                "status": status,
                "declarations": declarations.get(key, []),
                "producerReferences": producer_references,
                "readerReferences": reader_references,
                "derivedReaderReferences": derived_reader_references,
            }
        )

    counts: dict[str, int] = {}
    for item in statuses:
        counts[item["status"]] = counts.get(item["status"], 0) + 1
    unwired = [
        item["key"] for item in statuses
        if item["status"] == "UNWIRED"
    ]
    ui_only = [
        item["key"] for item in statuses
        if item["status"] == "UI_ONLY"
    ]
    unmatched_ui_only_keys = sorted(ui_only_keys - set(declarations))
    report = {
        "schema": "odebug-re-settings-audit-v1",
        "profile": str(profile["path"]) if profile else None,
        "plists": [str(path) for path in plist_paths],
        "sources": {
            role: [str(path) for path in paths]
            for role, paths in sources.items()
        },
        "declaredKeyCount": len(declarations),
        "statusCounts": counts,
        "keys": statuses,
        "unwired": unwired,
        "uiOnly": ui_only,
        "uiOnlyReasons": {
            key: ui_only_reasons[key]
            for key in ui_only
            if key in ui_only_reasons
        },
        "unmatchedUiOnlyKeys": unmatched_ui_only_keys,
        "runtimeOnly": sorted(runtime_only),
        "channelMismatches": channel_mismatches,
        "limitations": [
            "Static scan follows literal preference getters; runtime-computed keys need a targeted !re trace.",
            "Comments are ignored; generated or external dependency sources must be supplied explicitly.",
        ],
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(
        json.dumps(
            {
                "declared": len(declarations),
                "statusCounts": counts,
                "unwired": len(unwired),
            },
            ensure_ascii=False,
        )
    )
    return 1 if unwired or channel_mismatches or unmatched_ui_only_keys else 0


if __name__ == "__main__":
    raise SystemExit(main())

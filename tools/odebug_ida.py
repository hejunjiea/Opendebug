#!/usr/bin/env python3
"""Unified entry point for ODebug IDA-first replica tooling."""

from __future__ import annotations

import argparse
import shlex
import subprocess
import sys
from pathlib import Path


TOOLS = Path(__file__).resolve().parent
IDA_CANDIDATES = (
    Path("/Applications/IDA Professional 9.4.app/Contents/MacOS/idat"),
    Path("/Applications/IDA Professional 9.0.app/Contents/MacOS/idat64"),
)


def run(tool: str, arguments: list[str]) -> int:
    return subprocess.run([sys.executable, str(TOOLS / tool), *arguments]).returncode


def default_idat() -> Path | None:
    return next((path for path in IDA_CANDIDATES if path.exists()), None)


def run_ida(idat: Path, script: Path, arguments: list[str], log: Path, db: Path) -> int:
    script_line = " ".join([shlex.quote(str(script)), *map(shlex.quote, arguments)])
    return subprocess.run(
        [str(idat), "-A", "-S" + script_line, "-L" + str(log), str(db)]
    ).returncode


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    scan = sub.add_parser("scan")
    scan.add_argument("source", type=Path)
    scan.add_argument("--out", type=Path, required=True)
    scan.add_argument("--strip-suffix", action="append", default=[])
    scan.add_argument("--map", action="append", default=[])
    scan.add_argument("--map-file", type=Path)

    plan = sub.add_parser("plan")
    plan.add_argument("--ida", type=Path, required=True)
    plan.add_argument("--source", type=Path, required=True)
    plan.add_argument("--out", type=Path, required=True)
    plan.add_argument("--markdown", type=Path)
    plan.add_argument("--built-dependencies-dir", type=Path)

    skeleton = sub.add_parser("skeleton")
    skeleton.add_argument("--ida", type=Path, required=True)
    skeleton.add_argument("--out", type=Path, required=True)

    diff = sub.add_parser("diff")
    diff.add_argument("--original", type=Path, required=True)
    diff.add_argument("--replica", type=Path, required=True)
    diff.add_argument("--out", type=Path, required=True)

    coverage = sub.add_parser("coverage")
    coverage.add_argument("--ida", type=Path, required=True)
    coverage.add_argument("--implemented", type=Path, required=True)
    coverage.add_argument("--out", type=Path, required=True)
    coverage.add_argument("--csv", type=Path)

    lint = sub.add_parser("lint")
    lint.add_argument("--ida", type=Path, required=True)
    lint.add_argument("--source", type=Path, required=True)
    lint.add_argument("--out", type=Path, required=True)
    lint.add_argument("--ignore-not-in-ida", action="store_true")

    callgraph = sub.add_parser("callgraph")
    callgraph.add_argument("--source", type=Path, required=True)
    callgraph.add_argument("--out", type=Path, required=True)

    patch_evidence = sub.add_parser("patch-evidence")
    patch_evidence.add_argument("--ida", type=Path, required=True)
    patch_evidence.add_argument("--source", type=Path, required=True)
    patch_evidence.add_argument("--patch", type=Path, required=True)
    patch_evidence.add_argument("--report", type=Path, required=True)
    patch_evidence.add_argument("--patch-root", type=Path)
    patch_evidence.add_argument("--apply", action="store_true")
    patch_evidence.add_argument("--only-required", action="store_true")

    export = sub.add_parser("export")
    export.add_argument("--idat", type=Path)
    export.add_argument("--db", type=Path, required=True)
    export.add_argument("--out", type=Path, required=True)
    export.add_argument("--log", type=Path)
    export.add_argument("--include-strings", action="store_true")

    import_runtime = sub.add_parser("import-runtime")
    import_runtime.add_argument("--idat", type=Path)
    import_runtime.add_argument("--db", type=Path, required=True)
    import_runtime.add_argument("--evidence", type=Path, required=True)
    import_runtime.add_argument("--report", type=Path, required=True)
    import_runtime.add_argument("--log", type=Path)

    pseudocode = sub.add_parser("pseudocode")
    pseudocode.add_argument("--idat", type=Path)
    pseudocode.add_argument("--db", type=Path, required=True)
    pseudocode.add_argument("--out", type=Path, required=True)
    pseudocode.add_argument("--class", action="append", dest="classes", default=[])
    pseudocode.add_argument("--evidence", type=Path)
    pseudocode.add_argument("--include-compiler-generated", action="store_true")
    pseudocode.add_argument("--log", type=Path)

    args = parser.parse_args()
    if args.command == "scan":
        values = [str(args.source), "--out", str(args.out)]
        for suffix in args.strip_suffix:
            values.extend(["--strip-suffix", suffix])
        for mapping in args.map:
            values.extend(["--map", mapping])
        if args.map_file:
            values.extend(["--map-file", str(args.map_file)])
        return run("odebug_source_scan.py", values)
    if args.command == "plan":
        values = ["--ida", str(args.ida), "--source", str(args.source), "--out", str(args.out)]
        if args.markdown:
            values.extend(["--markdown", str(args.markdown)])
        if args.built_dependencies_dir:
            values.extend([
                "--built-dependencies-dir",
                str(args.built_dependencies_dir),
            ])
        return run("odebug_replication_plan.py", values)
    if args.command == "skeleton":
        return run("odebug_skeleton.py", ["--ida", str(args.ida), "--out", str(args.out)])
    if args.command == "diff":
        return run(
            "odebug_ida_diff.py",
            ["--original", str(args.original), "--replica", str(args.replica), "--out", str(args.out)],
        )
    if args.command == "lint":
        values = [
            "--ida", str(args.ida),
            "--source", str(args.source),
            "--out", str(args.out),
        ]
        if args.ignore_not_in_ida:
            values.append("--ignore-not-in-ida")
        return run(
            "odebug_evidence_lint.py",
            values,
        )
    if args.command == "callgraph":
        return run(
            "odebug_source_callgraph.py",
            ["--source", str(args.source), "--out", str(args.out)],
        )
    if args.command == "patch-evidence":
        values = [
            "--ida", str(args.ida),
            "--source", str(args.source),
            "--patch", str(args.patch),
            "--report", str(args.report),
        ]
        if args.apply:
            values.append("--apply")
        if args.patch_root:
            values.extend(["--patch-root", str(args.patch_root)])
        if args.only_required:
            values.append("--only-required")
        return run("odebug_evidence_patch.py", values)
    if args.command == "export":
        idat = args.idat or default_idat()
        if not idat:
            parser.error("no IDA idat/idat64 found; use --idat")
        log = args.log or args.out.with_suffix(".ida.log")
        values = ["--out", str(args.out)]
        if args.include_strings:
            values.append("--include-strings")
        return run_ida(idat, TOOLS / "ida_re_export.py", values, log, args.db)
    if args.command == "import-runtime":
        idat = args.idat or default_idat()
        if not idat:
            parser.error("no IDA idat/idat64 found; use --idat")
        log = args.log or args.report.with_suffix(".ida.log")
        values = ["--evidence", str(args.evidence), "--report", str(args.report)]
        return run_ida(idat, TOOLS / "ida_odebug_import.py", values, log, args.db)
    if args.command == "pseudocode":
        idat = args.idat or default_idat()
        if not idat:
            parser.error("no IDA idat/idat64 found; use --idat")
        log = args.log or args.out.with_suffix(".ida.log")
        values = ["--out", str(args.out)]
        for class_name in args.classes:
            values.extend(["--class", class_name])
        if args.evidence:
            values.extend(["--evidence", str(args.evidence)])
        if args.include_compiler_generated:
            values.append("--include-compiler-generated")
        return run_ida(idat, TOOLS / "ida_export_pseudocode.py", values, log, args.db)
    values = ["--ida", str(args.ida), "--implemented", str(args.implemented), "--out", str(args.out)]
    if args.csv:
        values.extend(["--csv", str(args.csv)])
    return run("odebug_re_coverage.py", values)


if __name__ == "__main__":
    raise SystemExit(main())

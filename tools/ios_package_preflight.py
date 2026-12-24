#!/usr/bin/env python3
"""Static preflight checks for a built iOS Debian package."""

from __future__ import annotations

import argparse
import hashlib
import json
import plistlib
import re
import stat
import subprocess
import tempfile
from pathlib import Path


def run(args: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(args, capture_output=True, text=True)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_control(text: str) -> dict[str, str]:
    fields: dict[str, str] = {}
    current = None
    for line in text.splitlines():
        if line.startswith((" ", "\t")) and current:
            fields[current] += "\n" + line
        elif ":" in line:
            current, value = line.split(":", 1)
            fields[current] = value.strip()
    return fields


MCP_CHUNK_BYTES = 32_000


def probe_checks(data: Path, metadata: Path, dylibs: list[Path], filters: dict,
                 bundle_id: str) -> dict[str, bool]:
    """Check a temporary single-app diagnostic package before it reaches a device."""
    dylib = dylibs[0] if len(dylibs) == 1 else None
    filter_path = dylib.with_suffix(".plist") if dylib is not None else None
    filter_entry = filters.get(str(filter_path.relative_to(data)), {}) if filter_path else {}
    payload = {path for path in data.rglob("*") if not path.is_dir() or path.is_symlink()}
    directory_chain = set()
    if dylib is not None:
        directory_chain = {parent for parent in dylib.parents if data in parent.parents}
    directories = {path for path in data.rglob("*") if path.is_dir() and not path.is_symlink()}
    return {
        "probePayload": bool(dylib and filter_path) and payload == {dylib, filter_path}
        and all(not path.is_symlink() and path.is_file() for path in payload)
        and directories == directory_chain,
        "probeFilterMode": bool(filter_path and filter_path.is_file() and
                                stat.S_IMODE(filter_path.stat().st_mode) == 0o644),
        "probeBinaryMode": bool(dylib and stat.S_IMODE(dylib.stat().st_mode) == 0o755),
        "probeDirectoryModes": all(stat.S_IMODE(path.stat().st_mode) == 0o755 for path in directories),
        "probeFilterExclusiveBundle": filter_entry.get("value") ==
                                      {"Filter": {"Bundles": [bundle_id]}},
        "probeNoMaintainerScripts": {path.name for path in metadata.iterdir()} <= {"control", "md5sums"},
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--deb", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--expect-id")
    parser.add_argument("--expect-version")
    parser.add_argument("--expect-arch")
    parser.add_argument("--expect-probe-bundle", help="require a plain two-file probe for this app only")
    parser.add_argument("--expect-prefs-short")
    parser.add_argument("--expect-prefs-build")
    parser.add_argument("--require-string", action="append", default=[])
    parser.add_argument(
        "--require-rpath",
        action="append",
        default=[],
        help="required LC_RPATH value for every dynamic library",
    )
    args = parser.parse_args()

    package = args.deb.resolve()
    members = run(["ar", "t", str(package)])
    archive_members = members.stdout.splitlines()
    checks: dict[str, bool] = {
        "archiveMembers": members.returncode == 0
        and len(archive_members) == 3
        and archive_members[0] == "debian-binary"
        and archive_members[1] in {"control.tar.gz", "control.tar.xz"}
        and archive_members[2] in {"data.tar.gz", "data.tar.lzma", "data.tar.xz"},
    }
    binaries: list[dict] = []
    filters: dict[str, dict] = {}
    gate_strings: dict[str, bool] = {}
    control: dict[str, str] = {}
    warning_list = []

    with tempfile.TemporaryDirectory(prefix="ios-package-preflight-") as temporary:
        root = Path(temporary)
        data = root / "data"
        metadata = root / "control"
        data.mkdir()
        metadata.mkdir()
        extract_data = run(["dpkg-deb", "-x", str(package), str(data)])
        extract_control = run(["dpkg-deb", "-e", str(package), str(metadata)])
        checks["extract"] = extract_data.returncode == 0 and extract_control.returncode == 0

        control_path = metadata / "control"
        if control_path.exists():
            control = parse_control(control_path.read_text(encoding="utf-8", errors="replace"))
        checks["controlReadable"] = bool(control)
        if args.expect_id:
            checks["packageId"] = control.get("Package") == args.expect_id
        if args.expect_version:
            checks["packageVersion"] = control.get("Version") == args.expect_version
        if args.expect_arch:
            checks["packageArchitecture"] = control.get("Architecture") == args.expect_arch

        dynamic_dir = data / "Library/MobileSubstrate/DynamicLibraries"
        dylibs = sorted(dynamic_dir.glob("*.dylib"))
        checks["dynamicLibrariesPresent"] = bool(dylibs)
        executable_paths = list(dylibs)

        prefs_infos = sorted((data / "Library/PreferenceBundles").glob("*/Info.plist"))
        prefs_info = {}
        if prefs_infos:
            info_path = prefs_infos[0]
            prefs_info = plistlib.loads(info_path.read_bytes())
            executable_name = prefs_info.get("CFBundleExecutable")
            if executable_name:
                executable_paths.append(info_path.parent / executable_name)
            if args.expect_prefs_short:
                checks["prefsShortVersion"] = (
                    prefs_info.get("CFBundleShortVersionString") == args.expect_prefs_short
                )
            if args.expect_prefs_build:
                checks["prefsBuildVersion"] = (
                    str(prefs_info.get("CFBundleVersion")) == args.expect_prefs_build
                )

        for path in executable_paths:
            if not path.exists():
                continue
            relative = str(path.relative_to(data))
            lipo = run(["lipo", "-info", str(path)])
            otool = run(["otool", "-l", str(path)])
            ldid = run(["ldid", "-e", str(path)])
            rpaths = re.findall(
                r"path\s+(@loader_path/[^\s]+)",
                otool.stdout,
            )
            binaries.append(
                {
                    "path": relative,
                    "size": path.stat().st_size,
                    "mode": oct(path.stat().st_mode & 0o777),
                    "sha256": sha256_file(path),
                    "arm64e": lipo.returncode == 0 and "arm64e" in lipo.stdout,
                    "codeSignature": "LC_CODE_SIGNATURE" in otool.stdout,
                    "ldidEntitlementsReadable": ldid.returncode == 0,
                    "rpaths": rpaths,
                }
            )

        checks["allBinariesArm64e"] = bool(binaries) and all(item["arm64e"] for item in binaries)
        checks["allBinariesHaveCodeSignature"] = all(item["codeSignature"] for item in binaries)
        checks["allLdidEntitlementsReadable"] = all(
            item["ldidEntitlementsReadable"] for item in binaries
        )
        if args.require_rpath:
            checks["allDylibsHaveRequiredRpaths"] = bool(dylibs) and all(
                args.require_rpath == item["rpaths"]
                for item in binaries
                if item["path"].endswith(".dylib")
            )

        filter_paths = sorted(
            [*dynamic_dir.glob("*.plist"), *dynamic_dir.glob("*.plist.off")]
        )
        for plist_path in filter_paths:
            relative = str(plist_path.relative_to(data))
            active = plist_path.suffix == ".plist"
            try:
                value = plistlib.loads(plist_path.read_bytes())
                filters[relative] = {"active": active, "valid": True, "value": value}
            except Exception as error:
                filters[relative] = {"active": active, "valid": False, "error": str(error)}
        checks["tweakFiltersValid"] = bool(filters) and all(
            item["valid"] for item in filters.values()
        )

        if args.expect_probe_bundle:
            checks.update(probe_checks(data, metadata, dylibs, filters, args.expect_probe_bundle))

        main_dylib = dynamic_dir / "JBOpenReborn.dylib"
        if not main_dylib.exists() and dylibs:
            main_dylib = dylibs[0]
        strings = run(["strings", str(main_dylib)]).stdout if main_dylib.exists() else ""
        gate_strings = {value: value in strings for value in args.require_string}
        if args.require_string:
            checks["requiredMainStrings"] = all(gate_strings.values())

    active_filter_count = sum(item["active"] for item in filters.values())
    package_size = package.stat().st_size
    report = {
        "schema": "odebug-ios-package-preflight-v1",
        "package": str(package),
        "packageSha256": sha256_file(package),
        "packageSize": package_size,
        "mcpWritePlan": {
            "chunkBytes": MCP_CHUNK_BYTES,
            "parts": (package_size + MCP_CHUNK_BYTES - 1) // MCP_CHUNK_BYTES,
        },
        "archiveMembers": archive_members,
        "control": control,
        "binaries": binaries,
        "tweakFilters": filters,
        "activeFilterCount": active_filter_count,
        "disabledFilterCount": len(filters) - active_filter_count,
        "prefsBundleInfo": prefs_info,
        "requiredMainStrings": gate_strings,
        "checks": checks,
        "warnings": warning_list,
        "allPass": bool(checks) and all(checks.values()),
        "deviceInstallPerformed": False,
    }
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(
        json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
        encoding="utf-8",
    )
    print(json.dumps({"allPass": report["allPass"], "checks": checks}))
    return 0 if report["allPass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

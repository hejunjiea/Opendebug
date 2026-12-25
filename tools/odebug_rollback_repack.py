#!/usr/bin/env python3
"""Rebuild a rollback DEB from a staging tree, restoring launchable file modes.

The first device rollback archive was assembled from copied files and lost the
executable bits on odebugd and the rescue helpers.  Its payload hashes and
dpkg installation were valid, but launchd could not execute the restored
daemon.  This tool never edits the source staging tree.  It copies, restores
the known executable modes, optionally installs the current maintainer script,
builds with dpkg-deb, and verifies the resulting archive against that copy.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile


EXECUTABLES = (
    "usr/bin/odebugd",
    "usr/libexec/odebug-ensure-safe-marker",
    "usr/libexec/odebug-rescue",
    "usr/libexec/odebug_rescue_launcher",
)
REQUIRED = ("DEBIAN/control", "DEBIAN/postinst", "DEBIAN/postrm", *EXECUTABLES)


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def snapshot(root: Path) -> tuple[dict[str, tuple[int, str]], dict[str, str]]:
    files: dict[str, tuple[int, str]] = {}
    links: dict[str, str] = {}
    for parent, dirs, names in os.walk(root, followlinks=False):
        dirs.sort()
        names.sort()
        for name in names:
            path = Path(parent) / name
            key = path.relative_to(root).as_posix()
            if path.is_symlink():
                links[key] = os.readlink(path)
            elif path.is_file():
                files[key] = (stat.S_IMODE(path.lstat().st_mode), sha256(path.read_bytes()))
            else:
                raise SystemExit(f"不支持的归档成员类型: {path}")
    return files, links


def archive_snapshot(blob: bytes) -> tuple[dict[str, tuple[int, str]], dict[str, str]]:
    files: dict[str, tuple[int, str]] = {}
    links: dict[str, str] = {}
    with tarfile.open(fileobj=io.BytesIO(blob), mode="r:") as archive:
        for member in archive.getmembers():
            key = member.name.removeprefix("./").rstrip("/")
            if not key:
                continue
            if member.isdir():
                continue
            if member.isfile():
                stream = archive.extractfile(member)
                assert stream is not None
                files[key] = (stat.S_IMODE(member.mode), sha256(stream.read()))
            elif member.issym():
                links[key] = member.linkname
            else:
                raise SystemExit(f"归档包含意外的成员类型: {member.name}")
    return files, links


def run(*args: str | Path) -> bytes:
    return subprocess.check_output([str(part) for part in args])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--staging", type=Path, required=True, help="unpacked rollback package tree")
    parser.add_argument("--out", type=Path, required=True, help="new .deb; must not already exist")
    parser.add_argument("--postinst", type=Path, help="optional corrected postinst for this snapshot")
    parser.add_argument("--dpkg-deb", default="dpkg-deb")
    args = parser.parse_args()
    staging = args.staging.resolve()
    output = args.out.resolve()
    if not staging.is_dir():
        raise SystemExit(f"回滚暂存目录不存在: {staging}")
    if output.exists():
        raise SystemExit(f"拒绝覆盖已有产物: {output}")
    if shutil.which(args.dpkg_deb) is None:
        raise SystemExit(f"找不到打包工具: {args.dpkg_deb}")
    missing = [name for name in REQUIRED if not (staging / name).is_file()]
    if missing:
        raise SystemExit("回滚暂存目录不完整: " + ", ".join(missing))
    if args.postinst:
        replacement = args.postinst.resolve().read_bytes()
        if not replacement.startswith(b"#!/bin/sh\n"):
            raise SystemExit("postinst 必须以 #!/bin/sh 开头")

    with tempfile.TemporaryDirectory(prefix="odebug-rollback-repack-") as tmp:
        work = Path(tmp) / "root"
        shutil.copytree(staging, work, symlinks=True)
        if args.postinst:
            (work / "DEBIAN/postinst").write_bytes(replacement)
        (work / "DEBIAN/postinst").chmod(0o755)
        (work / "DEBIAN/postrm").chmod(0o755)
        restored = []
        for relative in EXECUTABLES:
            if not (work / relative).is_file() or (work / relative).is_symlink():
                raise SystemExit(f"可执行文件不是普通文件: {relative}")
            before = stat.S_IMODE((work / relative).stat().st_mode)
            (work / relative).chmod(0o755)
            if before != 0o755:
                restored.append(relative)
        expected_files, expected_links = snapshot(work)
        control_dir = Path(tmp) / "control"
        output.parent.mkdir(parents=True, exist_ok=True)
        run(args.dpkg_deb, "-b", "--root-owner-group", "-Zxz", work, output)
        data_files, data_links = archive_snapshot(run(args.dpkg_deb, "--fsys-tarfile", output))
        run(args.dpkg_deb, "-e", output, control_dir)
        control_files, _ = snapshot(control_dir)
        if data_files != {k: v for k, v in expected_files.items() if not k.startswith("DEBIAN/")}:
            raise SystemExit("重新打包后的 payload 内容或权限与暂存副本不一致")
        if data_links != expected_links:
            raise SystemExit("重新打包后的符号链接与暂存副本不一致")
        if any(control_files.get(name) != expected_files.get("DEBIAN/" + name)
               for name in ("control", "postinst", "postrm", "md5sums") if "DEBIAN/" + name in expected_files):
            raise SystemExit("重新打包后的 control 元数据与暂存副本不一致")
        for relative in EXECUTABLES:
            if data_files[relative][0] != 0o755:
                raise SystemExit(f"归档中的可执行权限仍无效: {relative}")
        blob = output.read_bytes()
        print(f"回滚包: {output}")
        print(f"字节: {len(blob)}")
        print(f"SHA256: {sha256(blob)}")
        print(f"MD5: {hashlib.md5(blob).hexdigest()}")
        print("已恢复可执行权限: " + (", ".join(restored) if restored else "无需变更"))
        print("payload 成员、内容、权限、符号链接及 control 已回读校验")
    return 0


if __name__ == "__main__":
    sys.exit(main())

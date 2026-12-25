#!/usr/bin/env python3
"""按 Sileo 兼容顺序重排最新 OpenDebug deb 的 control，并核对 Changelog 约束。

Theos/dm.pl 会把 Architecture、Version、Installed-Size 放到 control 末尾，Sileo
在部分版本上会因此显示 Bad deb。打包完成后原位解包、重排字段再以相同版本重打，
不修改 payload 或版本号；额外字段（如 Replica-Fix）保留在 Section 之后。
"""

import glob
import os
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ORDER = [
    "Package", "Name", "Depends", "Changelog", "Architecture", "Version",
    "Installed-Size", "Description", "Maintainer", "Author", "Section",
]


def parse_fields(text):
    fields = {}
    key = None
    for line in text.splitlines():
        if line[:1] in (" ", "\t") and key:
            fields[key] += "\n" + line
        elif ":" in line:
            key, value = line.split(":", 1)
            key = key.strip()
            fields[key] = value.strip()
        else:
            raise SystemExit(f"无法解析 control 行: {line!r}")
    return fields


def main():
    debs = glob.glob(os.path.join(ROOT, "packages", "com.tanyou.odebug_*.deb"))
    if not debs:
        raise SystemExit("packages/ 下没有 OpenDebug deb，未重排")
    deb = max(debs, key=os.path.getmtime)
    tmp = tempfile.mkdtemp(prefix="odbg-control-")
    try:
        package_root = os.path.join(tmp, "root")
        subprocess.run(["dpkg-deb", "-R", deb, package_root], check=True)
        # Finder can recreate .DS_Store in a staging directory between the
        # make hook and the final control repack. Strip it from the unpacked
        # payload so it never ships at / (or beside a bundle).
        subprocess.run(
            ["find", package_root, "-name", ".DS_Store", "-type", "f", "-delete"],
            check=True,
        )
        control_path = os.path.join(package_root, "DEBIAN", "control")
        with open(control_path, encoding="utf-8") as f:
            fields = parse_fields(f.read())
        missing = [key for key in ORDER if key not in fields]
        if missing:
            raise SystemExit(f"control 缺少字段: {', '.join(missing)}")
        changelog = fields["Changelog"]
        if len(changelog) > 1000:
            raise SystemExit(f"Changelog {len(changelog)} 字，超过 Sileo 1000 字上限")
        if any(bad in changelog for bad in ("｜", "—", "×")):
            raise SystemExit("Changelog 含全角 ｜、em dash — 或 ×，请改为 ASCII")
        # Theos appends a Debian revision during packaging (e.g. -2+debug);
        # the source Changelog names the upstream version only.
        upstream = fields["Version"].split("-", 1)[0]
        if not re.match(r"^" + re.escape(upstream) + r"(?:$|[:\s])", changelog):
            raise SystemExit(
                f"Changelog 首行版本必须与 Version 的上游版本 {upstream} 一致"
            )
        extras = [key for key in fields if key not in ORDER]
        with open(control_path, "w", encoding="utf-8") as f:
            for key in ORDER + extras:
                f.write(f"{key}: {fields[key]}\n")
        subprocess.run(
            ["dpkg-deb", "-b", "--root-owner-group", "-Zxz", package_root, deb],
            check=True,
        )
        print(f"Repacked Sileo control order: {os.path.relpath(deb, ROOT)}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())

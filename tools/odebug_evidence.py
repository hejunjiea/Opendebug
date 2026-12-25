#!/usr/bin/env python3
"""Grouped evidence recording for the ODebug host client (stdlib only).

An evidence directory is written in a fixed, human-readable layout:

    manifest.json            identity / results / logs / screenshots summary
    integrity/checksums.json SHA-256 and size for every managed evidence file
    results/results.json     exit code, per-command results and checks
    results/commands.jsonl   one JSON object per console/daemon exchange
    logs/console.log         sanitized 4321 transcript
    logs/daemon.log          sanitized 4322 transcript
    screenshots/NNN-label.jpg screenshots captured by shot/--verify

The debug token is never written intentionally: every text field passes through
scrub(), which removes ``AUTH <token>`` prefixes and standalone occurrences of
the configured token.  Finalization seals the managed files with checksums;
export_zip verifies the source and archive before atomically publishing it.
Run ``python3 tools/odebug_evidence.py verify <directory-or-zip>`` later to
detect edits, missing files, or unexpected files in the managed groups.
"""

import hashlib
import json
import os
import re
import sys
import time
import zipfile
from pathlib import Path


SCHEMA = "odebug.evidence.v1"
TOOL_NAME = "odebug_mobile"
RESPONSE_EXCERPT_LIMIT = 4000
INTEGRITY_RELATIVE = "integrity/checksums.json"
_MANAGED_ROOTS = ("results", "logs", "screenshots")

_AUTH_PATTERN = re.compile(r"(?i)\bAUTH\s+([^\s]+)")
_SAFE_LABEL = re.compile(r"[^A-Za-z0-9_.-]+")
_CHUNK_BYTES = 1024 * 1024


def scrub_text(text, secrets=()):
    """Remove AUTH credentials and standalone secret values from text."""
    if text is None:
        return ""
    value = str(text)
    value = _AUTH_PATTERN.sub("AUTH ***", value)
    for secret in secrets:
        if not secret:
            continue
        pattern = re.compile(
            r"(?<![A-Za-z0-9_])" + re.escape(str(secret)) + r"(?![A-Za-z0-9_])"
        )
        value = pattern.sub("***", value)
    return value


def _sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def _sha256_file(path):
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as handle:
        while True:
            chunk = handle.read(_CHUNK_BYTES)
            if not chunk:
                break
            size += len(chunk)
            digest.update(chunk)
    return digest.hexdigest(), size


def _atomic_write_bytes(path, data):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(
        ".%s.%d.%d.tmp" % (path.name, os.getpid(), time.time_ns())
    )
    try:
        with temporary.open("xb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass


def _managed_relative_paths(root):
    """List regular managed files; report symlinks and special files as problems."""
    root = Path(root)
    found = []
    problems = []
    for group in _MANAGED_ROOTS:
        base = root / group
        if not base.exists():
            continue
        if base.is_symlink() or not base.is_dir():
            problems.append("受管目录不是普通目录: %s" % group)
            continue
        for path in sorted(base.rglob("*")):
            relative = path.relative_to(root).as_posix()
            if path.is_symlink():
                problems.append("受管目录中发现符号链接: %s" % relative)
            elif path.is_file():
                found.append(relative)
            elif not path.is_dir():
                problems.append("受管目录中发现特殊文件: %s" % relative)
    return sorted(found), problems


def _valid_relative_path(value):
    if not isinstance(value, str) or not value or "\\" in value or "\x00" in value:
        return False
    candidate = Path(value)
    if candidate.is_absolute() or candidate.as_posix() != value:
        return False
    parts = candidate.parts
    return (
        len(parts) >= 2
        and parts[0] in _MANAGED_ROOTS
        and all(part not in ("", ".", "..") for part in parts)
    )


def _parse_manifest_and_checksums(manifest_bytes, checksum_bytes):
    problems = []
    try:
        manifest = json.loads(manifest_bytes.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as error:
        return None, {}, ["无法解析 manifest.json: %s" % error]
    if not isinstance(manifest, dict):
        return None, {}, ["manifest.json 顶层必须是对象"]
    if manifest.get("schema") != SCHEMA or manifest.get("tool") != TOOL_NAME:
        problems.append("manifest.json 的 schema 或 tool 不匹配")
    if manifest.get("token_included") is not False:
        problems.append("manifest.json 必须声明 token_included=false")
    groups = manifest.get("groups")
    integrity = groups.get("integrity") if isinstance(groups, dict) else None
    if not isinstance(integrity, dict):
        return manifest, {}, problems + ["manifest.json 缺少 integrity 分组"]
    if integrity.get("algorithm") != "sha256" or integrity.get("file") != INTEGRITY_RELATIVE:
        problems.append("integrity 分组的算法或文件路径无效")
    if not isinstance(checksum_bytes, bytes):
        problems.append("缺少完整性清单: %s" % INTEGRITY_RELATIVE)
        return manifest, {}, problems
    if integrity.get("sha256") != _sha256_bytes(checksum_bytes):
        problems.append("完整性清单的 SHA-256 与 manifest.json 不一致")
    try:
        checksums = json.loads(checksum_bytes.decode("utf-8"))
        files = checksums.get("files")
        if (
            checksums.get("schema") != SCHEMA + ".integrity"
            or checksums.get("algorithm") != "sha256"
            or not isinstance(files, list)
        ):
            problems.append("完整性清单格式无效")
            return manifest, {}, problems
        entries = {}
        for item in files:
            if not isinstance(item, dict):
                problems.append("完整性清单包含非对象条目")
                continue
            relative = item.get("path")
            if not _valid_relative_path(relative):
                problems.append("完整性清单包含不安全或越界的路径: %r" % (relative,))
                continue
            if relative in entries:
                problems.append("完整性清单包含重复路径: %s" % relative)
                continue
            size = item.get("bytes")
            digest = item.get("sha256")
            if (
                not isinstance(size, int)
                or isinstance(size, bool)
                or size < 0
                or not isinstance(digest, str)
                or re.fullmatch(r"[0-9a-f]{64}", digest) is None
            ):
                problems.append("完整性清单条目无效: %s" % relative)
                continue
            entries[relative] = {"bytes": size, "sha256": digest}
    except (UnicodeDecodeError, json.JSONDecodeError, AttributeError) as error:
        problems.append("无法解析完整性清单: %s" % error)
        return manifest, {}, problems
    if integrity.get("entries") != len(entries):
        problems.append("integrity.entries 与清单条目数不一致")
    return manifest, entries, problems


def verify_evidence_directory(directory):
    """Return problems found in a sealed evidence directory; empty means valid."""
    directory = Path(directory)
    manifest_path = directory / "manifest.json"
    checksum_path = directory / INTEGRITY_RELATIVE
    if manifest_path.is_symlink() or checksum_path.is_symlink():
        return ["manifest.json 或完整性清单是符号链接，拒绝校验"]
    try:
        manifest_bytes = manifest_path.read_bytes()
        checksum_bytes = checksum_path.read_bytes()
    except OSError as error:
        return ["无法读取证据文件: %s" % error]
    _manifest, entries, problems = _parse_manifest_and_checksums(manifest_bytes, checksum_bytes)
    actual, layout_problems = _managed_relative_paths(directory)
    problems.extend(layout_problems)
    expected = set(entries)
    for relative in sorted(expected - set(actual)):
        problems.append("缺少受管证据文件: %s" % relative)
    for relative in sorted(set(actual) - expected):
        problems.append("存在未登记的受管文件: %s" % relative)
    for relative in sorted(expected & set(actual)):
        path = directory / relative
        try:
            digest, size = _sha256_file(path)
        except OSError as error:
            problems.append("无法读取 %s: %s" % (relative, error))
            continue
        if size != entries[relative]["bytes"] or digest != entries[relative]["sha256"]:
            problems.append("文件内容或大小已变化: %s" % relative)
    return problems


def verify_evidence_zip(zip_path):
    """Return problems found in an exported evidence archive; empty means valid."""
    zip_path = Path(zip_path)
    try:
        with zipfile.ZipFile(zip_path, "r") as archive:
            names = archive.namelist()
            problems = []
            if len(names) != len(set(names)):
                problems.append("压缩包包含重复条目")
            if "manifest.json" not in names or INTEGRITY_RELATIVE not in names:
                return problems + ["压缩包缺少 manifest.json 或完整性清单"]
            manifest_bytes = archive.read("manifest.json")
            checksum_bytes = archive.read(INTEGRITY_RELATIVE)
            _manifest, entries, parsed = _parse_manifest_and_checksums(
                manifest_bytes, checksum_bytes
            )
            problems.extend(parsed)
            managed_names = []
            for name in names:
                if name.endswith("/"):
                    continue
                if name.startswith("/") or "\\" in name or ".." in Path(name).parts:
                    problems.append("压缩包包含不安全路径: %s" % name)
                    continue
                info = archive.getinfo(name)
                if ((info.external_attr >> 16) & 0o170000) == 0o120000:
                    problems.append("压缩包包含符号链接条目: %s" % name)
                    continue
                parts = Path(name).parts
                if parts and parts[0] in _MANAGED_ROOTS:
                    managed_names.append(name)
                elif name.startswith("integrity/") and name != INTEGRITY_RELATIVE:
                    problems.append("压缩包存在未预期的完整性目录文件: %s" % name)
                elif name not in ("manifest.json", INTEGRITY_RELATIVE) and "/" not in name:
                    problems.append("压缩包存在未预期的顶层文件: %s" % name)
            expected = set(entries)
            for name in sorted(expected - set(managed_names)):
                problems.append("压缩包缺少受管证据文件: %s" % name)
            for name in sorted(set(managed_names) - expected):
                problems.append("压缩包存在未登记的受管文件: %s" % name)
            for name in sorted(expected & set(managed_names)):
                try:
                    info = archive.getinfo(name)
                    data = archive.read(name)
                except (KeyError, OSError, zipfile.BadZipFile) as error:
                    problems.append("无法读取压缩包条目 %s: %s" % (name, error))
                    continue
                if info.file_size != entries[name]["bytes"] or len(data) != info.file_size:
                    problems.append("压缩包条目大小不一致: %s" % name)
                if _sha256_bytes(data) != entries[name]["sha256"]:
                    problems.append("压缩包条目内容校验失败: %s" % name)
            return problems
    except (OSError, zipfile.BadZipFile, EOFError) as error:
        return ["无法读取证据压缩包: %s" % error]


def verify_evidence(target):
    """Verify either an extracted evidence directory or an exported zip archive."""
    target = Path(target)
    if target.is_dir():
        return verify_evidence_directory(target)
    if target.is_file():
        return verify_evidence_zip(target)
    return ["证据路径不存在: %s" % target]


class EvidenceRecorder:
    """Collect sanitized exchanges, screenshots and checks into a new directory."""

    def __init__(self, directory, *, host, console_port, daemon_port, token=None, clock=time.time):
        self.directory = Path(directory)
        if self.directory.exists():
            if not self.directory.is_dir():
                raise NotADirectoryError("evidence directory is not a directory: %s" % self.directory)
            if any(self.directory.iterdir()):
                raise FileExistsError(
                    "evidence directory must be empty (use a new run directory): %s" % self.directory
                )
        self.host = host
        self.console_port = int(console_port)
        self.daemon_port = int(daemon_port)
        self._secrets = tuple(str(item) for item in (token,) if item)
        self._clock = clock
        self._started_at = float(clock())
        self._finished_at = None
        self._events = []
        self._checks = []
        self._identity = {}
        self._screenshots = []
        self._closed = False
        self._screenshot_seq = 0
        self._event_seq = 0

        for relative in ("", "results", "logs", "screenshots", "integrity"):
            (self.directory / relative).mkdir(parents=True, exist_ok=True)
        self.console_log = self.directory / "logs" / "console.log"
        self.daemon_log = self.directory / "logs" / "daemon.log"
        self.results_path = self.directory / "results" / "results.json"
        self.commands_path = self.directory / "results" / "commands.jsonl"
        self.manifest_path = self.directory / "manifest.json"
        for path in (self.console_log, self.daemon_log, self.commands_path):
            with path.open("xb"):
                pass

    @property
    def closed(self):
        return self._closed

    def _require_open(self):
        if self._closed:
            raise RuntimeError("evidence recorder is already finalized")

    def sanitize(self, text):
        return scrub_text(text, self._secrets)

    def _now(self):
        return float(self._clock())

    def set_identity(self, key, value):
        """Record one identity fact (host, ports, screen contract, ...)."""
        self._require_open()
        self._identity[str(key)] = value if isinstance(value, bool) else self.sanitize(value)
        return self._identity[str(key)]

    def add_check(self, name, ok, detail=""):
        """Record one named pass/fail check."""
        self._require_open()
        entry = {"name": self.sanitize(name), "ok": bool(ok), "detail": self.sanitize(detail)}
        self._checks.append(entry)
        return entry

    def record_exchange(self, channel, command, response, *, ok=True, duration_ms=None, error=None):
        """Record one console/daemon command exchange and append it to the logs."""
        self._require_open()
        if channel not in ("console", "daemon"):
            raise ValueError("channel must be console or daemon")
        self._event_seq += 1
        timestamp = self._now()
        clean_command = self.sanitize(command)
        clean_response = self.sanitize(response or "")
        event = {
            "seq": self._event_seq,
            "time": round(timestamp, 3),
            "channel": channel,
            "command": clean_command,
            "ok": bool(ok),
            "duration_ms": None if duration_ms is None else int(duration_ms),
            "response_excerpt": clean_response[:RESPONSE_EXCERPT_LIMIT],
        }
        if error:
            event["error"] = self.sanitize(error)
        self._events.append(event)
        log_path = self.console_log if channel == "console" else self.daemon_log
        stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(timestamp))
        with log_path.open("a", encoding="utf-8") as handle:
            handle.write(
                "### %06d %s %s\n> %s\n%s\n"
                % (event["seq"], stamp, channel, clean_command, clean_response)
            )
        with self.commands_path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(event, ensure_ascii=False) + "\n")
        return event

    def save_screenshot(self, label, payload):
        """Store one JPEG payload under screenshots/ and return its manifest entry."""
        self._require_open()
        if not isinstance(payload, (bytes, bytearray)):
            raise TypeError("screenshot payload must be bytes")
        data = bytes(payload)
        self._screenshot_seq += 1
        safe = _SAFE_LABEL.sub("-", str(label or "shot")).strip("-") or "shot"
        relative = "screenshots/%03d-%s.jpg" % (self._screenshot_seq, safe)
        with (self.directory / relative).open("xb") as handle:
            handle.write(data)
        entry = {
            "seq": self._screenshot_seq,
            "label": safe,
            "file": relative,
            "bytes": len(data),
            "sha256": hashlib.sha256(data).hexdigest(),
        }
        self._screenshots.append(entry)
        return entry

    def finalize(self, *, exit_code=0, error=None):
        """Write results, checksums and manifest; return the manifest dict."""
        self._require_open()
        self._finished_at = self._now()
        clean_error = self.sanitize(error) if error else None
        ok = int(exit_code) == 0 and clean_error is None
        results = {
            "schema": SCHEMA,
            "tool": TOOL_NAME,
            "started_at": round(self._started_at, 3),
            "finished_at": round(self._finished_at, 3),
            "duration_s": round(self._finished_at - self._started_at, 3),
            "host": self.host,
            "ports": {"console": self.console_port, "daemon": self.daemon_port},
            "exit_code": int(exit_code),
            "ok": ok,
            "error": clean_error,
            "checks": list(self._checks),
            "commands": list(self._events),
        }
        results_bytes = (json.dumps(results, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(self.results_path, results_bytes)

        managed, problems = _managed_relative_paths(self.directory)
        if problems:
            raise OSError("; ".join(problems))
        checksum_entries = []
        for relative in managed:
            digest, size = _sha256_file(self.directory / relative)
            checksum_entries.append({"path": relative, "bytes": size, "sha256": digest})
        checksums = {
            "schema": SCHEMA + ".integrity",
            "algorithm": "sha256",
            "files": checksum_entries,
        }
        checksum_bytes = (json.dumps(checksums, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(self.directory / INTEGRITY_RELATIVE, checksum_bytes)

        identity = {
            "host": self.host,
            "console_port": self.console_port,
            "daemon_port": self.daemon_port,
        }
        identity.update(self._identity)
        manifest = {
            "schema": SCHEMA,
            "tool": TOOL_NAME,
            "created_at": round(self._started_at, 3),
            "finished_at": round(self._finished_at, 3),
            "host": self.host,
            "ports": {"console": self.console_port, "daemon": self.daemon_port, "mcp": 8090},
            "token_included": False,
            "groups": {
                "identity": identity,
                "results": {
                    "file": "results/results.json",
                    "exit_code": int(exit_code),
                    "ok": ok,
                    "command_count": len(self._events),
                    "check_count": len(self._checks),
                    "checks": list(self._checks),
                },
                "logs": {
                    "console": "logs/console.log",
                    "daemon": "logs/daemon.log",
                    "command_count": len(self._events),
                },
                "screenshots": {"count": len(self._screenshots), "items": list(self._screenshots)},
                "integrity": {
                    "algorithm": "sha256",
                    "file": INTEGRITY_RELATIVE,
                    "sha256": _sha256_bytes(checksum_bytes),
                    "entries": len(checksum_entries),
                },
            },
        }
        manifest_bytes = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        _atomic_write_bytes(self.manifest_path, manifest_bytes)
        self._closed = True
        return manifest

    def export_zip(self, zip_path=None):
        """Verify the sealed evidence and atomically publish a checked zip archive."""
        if not self._closed:
            raise RuntimeError("finalize() must be called before export_zip()")
        problems = verify_evidence_directory(self.directory)
        if problems:
            raise OSError("证据目录完整性校验失败: " + "; ".join(problems))
        target = Path(zip_path) if zip_path else self.directory.with_suffix(".zip")
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_name(
            ".%s.%d.%d.tmp" % (target.name, os.getpid(), time.time_ns())
        )
        members = ["manifest.json", INTEGRITY_RELATIVE]
        managed, _layout_problems = _managed_relative_paths(self.directory)
        members.extend(managed)
        try:
            with zipfile.ZipFile(temporary, "x", compression=zipfile.ZIP_DEFLATED) as archive:
                for relative in members:
                    archive.write(self.directory / relative, relative)
            problems = verify_evidence_zip(temporary)
            if problems:
                raise OSError("证据压缩包自检失败: " + "; ".join(problems))
            os.replace(temporary, target)
        finally:
            try:
                temporary.unlink()
            except FileNotFoundError:
                pass
        return target


def main(argv=None):
    arguments = list(sys.argv[1:] if argv is None else argv)
    if len(arguments) != 2 or arguments[0] != "verify":
        print("用法：python3 tools/odebug_evidence.py verify <证据目录或 ZIP>", file=sys.stderr)
        return 2
    target = Path(arguments[1])
    problems = verify_evidence(target)
    if problems:
        print("证据完整性校验失败：%s" % target, file=sys.stderr)
        for problem in problems:
            print(" - %s" % problem, file=sys.stderr)
        return 1
    print("证据完整性校验通过：%s" % target)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

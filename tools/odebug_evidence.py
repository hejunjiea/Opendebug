#!/usr/bin/env python3
"""Grouped evidence recording for the ODebug host client (stdlib only).

An evidence directory is written in a fixed, human-readable layout:

    manifest.json            identity / results / logs / screenshots summary
    results/results.json     exit code, per-command results and checks
    results/commands.jsonl   one JSON object per console/daemon exchange
    logs/console.log         sanitized 4321 transcript
    logs/daemon.log          sanitized 4322 transcript
    screenshots/NNN-label.jpg screenshots captured by shot/--verify

The debug token is never written: every text field passes through scrub(),
which removes ``AUTH <token>`` prefixes and standalone occurrences of the
configured token.
"""

import hashlib
import json
import re
import time
import zipfile
from pathlib import Path


SCHEMA = "odebug.evidence.v1"
TOOL_NAME = "odebug_mobile"
RESPONSE_EXCERPT_LIMIT = 4000

_AUTH_PATTERN = re.compile(r"(?i)\bAUTH\s+([^\s]+)")
_SAFE_LABEL = re.compile(r"[^A-Za-z0-9_.-]+")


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


class EvidenceRecorder:
    """Collect sanitized exchanges, screenshots and checks into a directory."""

    def __init__(self, directory, *, host, console_port, daemon_port, token=None, clock=time.time):
        self.directory = Path(directory)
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

        for relative in ("", "results", "logs", "screenshots"):
            (self.directory / relative).mkdir(parents=True, exist_ok=True)
        self.console_log = self.directory / "logs" / "console.log"
        self.daemon_log = self.directory / "logs" / "daemon.log"
        self.results_path = self.directory / "results" / "results.json"
        self.commands_path = self.directory / "results" / "commands.jsonl"
        self.manifest_path = self.directory / "manifest.json"
        for path in (self.console_log, self.daemon_log, self.commands_path):
            path.write_text("", encoding="utf-8")

    @property
    def closed(self):
        return self._closed

    def sanitize(self, text):
        return scrub_text(text, self._secrets)

    def _now(self):
        return float(self._clock())

    def set_identity(self, key, value):
        """Record one identity fact (host, ports, screen contract, ...)."""
        self._identity[str(key)] = value if isinstance(value, bool) else self.sanitize(value)
        return self._identity[str(key)]

    def add_check(self, name, ok, detail=""):
        """Record one named pass/fail check."""
        entry = {"name": self.sanitize(name), "ok": bool(ok), "detail": self.sanitize(detail)}
        self._checks.append(entry)
        return entry

    def record_exchange(self, channel, command, response, *, ok=True, duration_ms=None, error=None):
        """Record one console/daemon command exchange and append it to the logs."""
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
        if not isinstance(payload, (bytes, bytearray)):
            raise TypeError("screenshot payload must be bytes")
        data = bytes(payload)
        self._screenshot_seq += 1
        safe = _SAFE_LABEL.sub("-", str(label or "shot")).strip("-") or "shot"
        relative = "screenshots/%03d-%s.jpg" % (self._screenshot_seq, safe)
        (self.directory / relative).write_bytes(data)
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
        """Write results/results.json and manifest.json; return the manifest dict."""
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
        self.results_path.write_text(
            json.dumps(results, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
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
            },
        }
        self.manifest_path.write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        self._closed = True
        return manifest

    def export_zip(self, zip_path=None):
        """Pack the finalized evidence directory into one zip archive."""
        if not self._closed:
            raise RuntimeError("finalize() must be called before export_zip()")
        target = Path(zip_path) if zip_path else self.directory.with_suffix(".zip")
        target.parent.mkdir(parents=True, exist_ok=True)
        resolved_target = target.resolve()
        with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for path in sorted(self.directory.rglob("*")):
                if not path.is_file() or path.resolve() == resolved_target:
                    continue
                archive.write(path, path.relative_to(self.directory).as_posix())
        return target

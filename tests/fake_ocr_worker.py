#!/usr/bin/env python3
"""Deterministic fake OCR worker for host tests of ODOCRWorkerClient.

Speaks the same 4-byte big-endian length + JSON framing as odebug-ocr-worker and
selects its behaviour from the request's "op" field. Never touches a device or a model.
"""
import json
import os
import select
import struct
import sys
import time

IDLE = float(os.environ.get("FAKE_OCR_IDLE", "0") or 0)


def read_exact(n):
    buf = b""
    while len(buf) < n:
        chunk = os.read(0, n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return buf


def send(obj):
    data = json.dumps(obj).encode("utf-8")
    os.write(1, struct.pack(">I", len(data)) + data)


def main():
    resources = ""
    argv = sys.argv[1:]
    if "--resources" in argv:
        i = argv.index("--resources")
        if i + 1 < len(argv):
            resources = argv[i + 1]
    while True:
        if IDLE > 0:
            ready, _, _ = select.select([0], [], [], IDLE)
            if not ready:
                return 0
        header = read_exact(4)
        if header is None:
            return 0
        (length,) = struct.unpack(">I", header)
        body = read_exact(length)
        if body is None:
            return 0
        req = json.loads(body.decode("utf-8"))
        op = req.get("op", "ping")
        if op == "echo":
            send({"echo": req, "pid": os.getpid(), "resources": resources})
        elif op == "error":
            send({"error": "boom"})
        elif op == "error_obj":
            send({"error": {"nested": 1}})
        elif op == "exit":
            sys.stderr.write("fake worker crash detail\n")
            sys.stderr.flush()
            os._exit(3)
        elif op == "badlen":
            os.write(1, struct.pack(">I", 0))
        elif op == "huge":
            os.write(1, struct.pack(">I", 2 * 1024 * 1024))
        elif op == "malformed":
            os.write(1, struct.pack(">I", 3) + b"oops")
        elif op == "array":
            data = b"[1,2,3]"
            os.write(1, struct.pack(">I", len(data)) + data)
        elif op == "sleep":
            time.sleep(float(req.get("seconds", 1.0)))
            send({"slept": req.get("seconds", 1.0), "pid": os.getpid()})
        elif op == "noise":
            sys.stderr.write("noisy diagnostic\n")
            sys.stderr.flush()
            send({"ok": True})
        elif op == "big":
            send({"blob": "x" * int(req.get("size", 200000))})
        else:
            send({"ok": True, "op": op, "pid": os.getpid()})


if __name__ == "__main__":
    sys.exit(main())

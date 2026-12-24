#!/usr/bin/env python3
"""Request a read-only SpringBoard receipt through the authenticated USB forward."""

import argparse
import json
import os
from pathlib import Path
import sys

from odebug_re_run import send_command
from odebug_springboard_image_identity import HASH_SCOPE, SCHEMA


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=14321, help="Mac loopback port forwarded over USB to device port 4321")
    parser.add_argument("--role", required=True, choices=("original", "candidate"))
    parser.add_argument("--run-id", required=True)
    parser.add_argument("--device-id", required=True)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()

    token = os.environ.get("ODEBUG_TOKEN", "")
    if not token or any(c.isspace() for c in token):
        print("A valid OpenDebug token must be configured in ODEBUG_TOKEN.", file=sys.stderr)
        return 2
    if not 1 <= args.port <= 65535 or any(
        not v or len(v) > 128 or any(c.isspace() for c in v) for v in (args.run_id, args.device_id)
    ):
        print("Invalid loopback port, run ID, or device ID.", file=sys.stderr)
        return 2
    request = json.dumps({"role": args.role, "runID": args.run_id, "deviceID": args.device_id},
                         ensure_ascii=True, separators=(",", ":"))
    try:
        reply = send_command("127.0.0.1", args.port, token, "!re springboard-image " + request,
                             timeout=5, idle_timeout=10)
        receipt = json.loads(reply)
        if not isinstance(receipt, dict) or receipt.get("schema") != SCHEMA:
            print("OpenDebug did not return a SpringBoard receipt. Check authentication, deployed build, and host.",
                  file=sys.stderr)
            return 1
        sample = receipt.get("imageSample")
        if (not isinstance(sample, dict) or sample.get("complete") is not True
                or sample.get("runtimeHashScope") != HASH_SCOPE
                or any(receipt.get(key) != value for key, value in
                       (("role", args.role), ("runID", args.run_id), ("deviceID", args.device_id)))):
            print("SpringBoard receipt was incomplete or did not match the requested round.", file=sys.stderr)
            return 1
        fd = os.open(args.out, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            json.dump(receipt, output, ensure_ascii=False)
            output.write("\n")
    except (OSError, ValueError):
        print("Unable to collect a complete authenticated receipt or write a new response file.", file=sys.stderr)
        return 1
    print("Saved the private receipt. Validate it together with the two other phases of this round.")
    return 0


if __name__ == "__main__":
    sys.exit(main())

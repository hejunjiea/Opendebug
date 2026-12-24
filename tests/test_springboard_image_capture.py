import contextlib
import io
import json
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import odebug_springboard_image_capture as capture


class CaptureTests(unittest.TestCase):
    def test_no_token_fails_before_connecting(self):
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / "receipt.json"
            with patch.dict("os.environ", {"ODEBUG_TOKEN": ""}), patch.object(sys, "argv", [
                "capture", "--role", "original", "--run-id", "round", "--device-id", "device",
                "--out", str(out)
            ]), patch.object(capture, "send_command") as sender, contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(capture.main(), 2)
            sender.assert_not_called()
            self.assertFalse(out.exists())

    def test_receipt_saved_to_private_file(self):
        receipt = dict(schema=capture.SCHEMA, role="original", runID="round", deviceID="device",
                       imageSample=dict(complete=True, runtimeHashScope=capture.HASH_SCOPE))
        with tempfile.TemporaryDirectory() as folder:
            out = Path(folder) / "receipt.json"
            with patch.dict("os.environ", {"ODEBUG_TOKEN": "test-fixture"}), patch.object(sys, "argv", [
                "capture", "--role", "original", "--run-id", "round", "--device-id", "device",
                "--out", str(out)
            ]), patch.object(capture, "send_command", return_value=json.dumps(receipt)) as sender, contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(capture.main(), 0)
            self.assertEqual(sender.call_args.args[:3], ("127.0.0.1", 14321, "test-fixture"))
            self.assertTrue(sender.call_args.args[3].startswith("!re springboard-image "))
            self.assertEqual(json.loads(out.read_bytes()), receipt)
            self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()

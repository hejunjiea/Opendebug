import base64
import socket
import sys
import threading
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import odebug_mobile  # noqa: E402


class OneShotServer:
    def __init__(self, payload):
        self.payload = payload
        self.received = b""
        self.server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.server.bind(("127.0.0.1", 0))
        self.server.listen(1)
        self.port = self.server.getsockname()[1]
        self.thread = threading.Thread(target=self._run, daemon=True)

    def _run(self):
        conn, _ = self.server.accept()
        with conn:
            self.received = conn.recv(4096)
            conn.sendall(self.payload)
        self.server.close()

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_):
        self.thread.join(timeout=2)
        self.server.close()


class ODebugMobileTests(unittest.TestCase):
    def test_read_response_strips_banner_and_end_marker(self):
        payload = (
            "\x1b[32mODebug 调试控制台: 输入 help 看命令菜单（可连续输入多条）\x1b[0m\n"
            "fixed=(0.0,0.0 430.0x932.0) interactionAllowed=YES\n"
            "__ODEBUG_END__\n"
        ).encode("utf-8")
        with OneShotServer(payload) as server:
            text = odebug_mobile.read_response(
                "127.0.0.1", server.port, "tok", "!screen", timeout=3.0
            )
        self.assertEqual(server.received, b"AUTH tok !screen\n")
        self.assertEqual(
            text.strip(), "fixed=(0.0,0.0 430.0x932.0) interactionAllowed=YES"
        )
        self.assertNotIn("ODEBUG_END", text)
        self.assertNotIn("输入 help", text)

    def test_read_response_accepts_connection_close_fallback(self):
        payload = "OK: old server without marker\n".encode("utf-8")
        with OneShotServer(payload) as server:
            text = odebug_mobile.read_response(
                "127.0.0.1", server.port, "tok", "!ps", timeout=3.0
            )
        self.assertEqual(text.strip(), "OK: old server without marker")

    def test_read_response_rejects_multiline_command(self):
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.read_response("127.0.0.1", 1, "tok", "!ps\nown")

    def test_decode_get_response_checks_base64_and_byte_count(self):
        payload = b"\xff\xd8hello-jpeg"
        text = (
            "OK: file=/tmp/x bytes=%d\n-----BEGIN BASE64-----\n%s\n-----END BASE64-----\n"
            % (len(payload), base64.b64encode(payload).decode("ascii"))
        )
        self.assertEqual(odebug_mobile.decode_get_response(text), payload)
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.decode_get_response(
                text.replace("bytes=%d" % len(payload), "bytes=999", 1)
            )
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.decode_get_response("OK: no block")

    def test_open_and_gesture_arguments_are_bounded_before_network(self):
        parser = odebug_mobile.build_parser()
        args = parser.parse_args(["--token", "t", "open", "com.apple.Preferences", "2500"])
        self.assertEqual(args.wait_ms, 2500)
        args = parser.parse_args(["--token", "t", "tap", "180", "277", "--verify"])
        self.assertTrue(args.verify)

        class NoNetwork:
            timeout = 1.0

            def console(self, *_args, **_kwargs):
                raise AssertionError("network must not be touched for invalid input")

        args = parser.parse_args(["--token", "t", "open", "com.apple.Preferences", "10001"])
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.command_open(NoNetwork(), args)
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.require_line_value("/tmp/a b", "device path")

    def test_screenshot_requires_success_header_and_valid_absolute_path(self):
        class Client:
            def __init__(self):
                self.commands = []

            def console(self, command):
                self.commands.append(command)
                return "FAIL: screenshot failed"

            def fetch(self, *_args):
                raise AssertionError("fetch must not run after a failed screenshot")

        client = Client()
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.MobileClient.screenshot(client, "relative.jpg")
        with self.assertRaises(odebug_mobile.ODebugError):
            odebug_mobile.MobileClient.screenshot(client, "/tmp/x.jpg")

    def test_text_preserves_spaces_and_rejects_newlines_before_network(self):
        parser = odebug_mobile.build_parser()
        args = parser.parse_args(["--token", "t", "text", "  你好 world  "])
        self.assertEqual(args.text, "  你好 world  ")
        calls = []

        class Client:
            def console(self, command):
                calls.append(command)
                return "✅ 已输入 12 个字符"

        self.assertEqual(odebug_mobile.command_text(Client(), args), 0)
        self.assertEqual(calls, ["!text   你好 world  "])

        class NoNetwork:
            timeout = 1.0

            def console(self, *_args, **_kwargs):
                raise AssertionError("network must not be touched for invalid input")

        for bad in ("", "a\nb", "a\rb", "a\x00b"):
            args = parser.parse_args(["--token", "t", "text", bad])
            with self.assertRaises(odebug_mobile.ODebugError):
                odebug_mobile.command_text(NoNetwork(), args)

    def test_key_command_reports_success_and_failure(self):
        parser = odebug_mobile.build_parser()
        args = parser.parse_args(["--token", "t", "key", "volumeUp"])
        self.assertEqual(args.key, "volumeUp")

        class Client:
            def __init__(self, response):
                self.response = response
                self.commands = []

            def console(self, command):
                self.commands.append(command)
                return self.response

        client = Client("✅ 已发送按键：volumeUp")
        self.assertEqual(odebug_mobile.command_key(client, args), 0)
        self.assertEqual(client.commands, ["!key volumeUp"])
        self.assertEqual(
            odebug_mobile.command_key(Client("❌ 按键失败：unknown key"), args), 1
        )

        class NoNetwork:
            timeout = 1.0

            def console(self, *_args, **_kwargs):
                raise AssertionError("network must not be touched for invalid input")

        for bad in ("", "a b", "enter\n!tap 1 2"):
            args = parser.parse_args(["--token", "t", "key", bad])
            with self.assertRaises(odebug_mobile.ODebugError):
                odebug_mobile.command_key(NoNetwork(), args)


if __name__ == "__main__":
    unittest.main()

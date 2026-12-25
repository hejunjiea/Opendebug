from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RefactorLayout1BTests(unittest.TestCase):
    def test_split_plugin_and_daemon_files_stay_bounded(self):
        plugin = ROOT / "src" / "plugin"
        daemon = ROOT / "src" / "daemon"
        files = [plugin / "TANDebugConsole.m", *sorted(plugin.glob("ODConsole*.m")),
                 daemon / "odebugd.m", *sorted(daemon.glob("ODDaemon*.m"))]
        self.assertGreaterEqual(len(files), 10)
        for path in files:
            with self.subTest(path=str(path.relative_to(ROOT))):
                lines = path.read_text(encoding="utf-8").splitlines()
                self.assertLessEqual(len(lines), 800)

    def test_console_dispatchers_remain_the_single_legacy_entry(self):
        console = (ROOT / "src" / "plugin" / "TANDebugConsole.m").read_text(encoding="utf-8")
        daemon = (ROOT / "src" / "daemon" / "odebugd.m").read_text(encoding="utf-8")
        self.assertIn("TANDebugConsoleEvaluateCommand", console)
        self.assertIn("dispatchCommand", daemon)
        # Old handlers moved out, but the dispatcher still routes the legacy syntax.
        for token in ("tan_cmd_open", "tan_cmd_touch", "TANREHandleCommand"):
            self.assertIn(token, console)
        for token in ('@"!get "', '@"!putb "', '@"!dpkg "'):
            self.assertIn(token, daemon)

    def test_capability_registrations_exist_for_both_sides(self):
        plugin = (ROOT / "src" / "plugin" / "ODConsoleCapabilities.m").read_text(encoding="utf-8")
        daemon = (ROOT / "src" / "daemon" / "ODDaemonCapabilities.m").read_text(encoding="utf-8")
        plugin_caps = re.findall(r'OD_CAPABILITY\(@"([^"]+)"', plugin)
        daemon_caps = re.findall(r'OD_CAPABILITY\(@"([^"]+)"', daemon)
        self.assertGreaterEqual(len(plugin_caps), 20)
        self.assertGreaterEqual(len(daemon_caps), 30)
        self.assertEqual(len(plugin_caps), len(set(plugin_caps)))
        self.assertEqual(len(daemon_caps), len(set(daemon_caps)))


if __name__ == "__main__":
    unittest.main()

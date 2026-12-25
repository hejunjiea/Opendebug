import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class RepositoryLayoutTests(unittest.TestCase):
    def test_core_sources_live_under_v3_dirs(self):
        expected = {
            "Tweak.xm": "plugin",
            "TANDebugConsole.m": "plugin",
            "TANDebugConsole.h": "plugin",
            "ODHIDManager.m": "plugin",
            "ODHIDManager.h": "plugin",
            "ODScreenManager.m": "plugin",
            "TANReverseEvidence.m": "plugin",
            "odebugd.m": "daemon",
            "odebug_rescue_launcher.c": "rescue",
        }
        for name, folder in expected.items():
            self.assertTrue((ROOT / "src" / folder / name).is_file(), name)
            self.assertFalse((ROOT / "src" / name).exists(), name)
            self.assertFalse((ROOT / name).exists(), name)
        for name in ("ODCapability.h", "ODCapability.m", "ODResult.h", "ODResult.m"):
            self.assertTrue((ROOT / "src" / "shared" / name).is_file(), name)

    def test_makefile_wildcard_sources(self):
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn("$(wildcard src/shared/*.m)", makefile)
        self.assertIn("$(wildcard src/plugin/*.m)", makefile)
        self.assertIn("$(wildcard src/plugin/*.xm)", makefile)
        self.assertIn("$(wildcard src/daemon/*.m)", makefile)
        self.assertIn("$(wildcard src/rescue/*.c)", makefile)
        self.assertNotIn("THEOS_DEVICE_IP =", makefile)
        self.assertNotIn("killall -9 SpringBoard", makefile)

    def test_build_scripts_and_templates_exist(self):
        for rel in ("build.sh", "test.sh", "install.sh",
                    "docs/templates/plugin.m", "docs/templates/daemon.m",
                    "docs/guide/新增功能.md"):
            self.assertTrue((ROOT / rel).is_file(), rel)

    def test_documentation_is_categorized(self):
        for rel in ("docs/README.md", "docs/guides/ida-name-audit.md",
                    "docs/reviews", "docs/evidence", "docs/logs",
                    "docs/history", "tools/README.md", "tests/README.md",
                    "evidence/README.md"):
            self.assertTrue((ROOT / rel).exists(), rel)
        readme = (ROOT / "README.md").read_text(encoding="utf-8")
        self.assertIn("docs/guides/ida-name-audit.md", readme)
        self.assertIn("docs/guides/ida-function-batch.md", readme)

    def test_control_and_daemon_version_match(self):
        control = (ROOT / "control").read_text(encoding="utf-8")
        daemon = "\n".join(p.read_text(encoding="utf-8") for p in sorted((ROOT / "src/daemon").glob("*.m")))
        version = control.split("Version: ", 1)[1].splitlines()[0].strip()
        self.assertIn(f'NSString *gVersion = @"{version}";', daemon)


if __name__ == "__main__":
    unittest.main()

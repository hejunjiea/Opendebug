import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


class RepositoryLayoutTests(unittest.TestCase):
    def test_core_sources_live_under_src(self):
        for name in ("Tweak.xm", "TANDebugConsole.m", "TANDebugConsole.h",
                     "odebugd.m", "ODHIDManager.m", "ODHIDManager.h",
                     "ODScreenManager.m", "TANReverseEvidence.m",
                     "odebug_rescue_launcher.c"):
            self.assertTrue((ROOT / "src" / name).is_file(), name)
            self.assertFalse((ROOT / name).exists(), name)

    def test_makefile_points_at_src(self):
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn("ODebug_FILES = src/Tweak.xm", makefile)
        self.assertIn("src/odebugd.m", makefile)
        self.assertIn("src/odebug_rescue_launcher.c", makefile)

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
        daemon = (ROOT / "src/odebugd.m").read_text(encoding="utf-8")
        version = control.split("Version: ", 1)[1].splitlines()[0].strip()
        self.assertIn(f'static NSString *gVersion = @"{version}";', daemon)


if __name__ == "__main__":
    unittest.main()

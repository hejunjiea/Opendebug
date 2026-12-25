#!/usr/bin/env python3
"""Publication guardrails: keep local evidence archives out of Git and stale resources out of builds."""

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent


class PublicationHygieneTests(unittest.TestCase):
    def test_local_source_archives_are_ignored(self):
        ignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
        self.assertIn("docs/merge/baseline/", ignore)
        self.assertIn("docs/merge/snapshots/*.tar.gz", ignore)
        self.assertIn("*.deb", ignore)

    def test_staging_removes_retired_root_plist(self):
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        after_stage = makefile.split("after-stage::", 1)[1].split("after-package::", 1)[0]
        self.assertIn("OpenDebugSettings.bundle/Root.plist", after_stage)
        self.assertIn("rm -f", after_stage)
        self.assertFalse((ROOT / "Settings" / "Resources" / "Root.plist").exists())
        settings_makefile = (ROOT / "Settings" / "Makefile").read_text(encoding="utf-8")
        settings_after_stage = settings_makefile.split("after-stage::", 1)[1]
        self.assertIn("OpenDebugSettings.bundle/Root.plist", settings_after_stage)
        self.assertIn("rm -f", settings_after_stage)


if __name__ == "__main__":
    unittest.main()

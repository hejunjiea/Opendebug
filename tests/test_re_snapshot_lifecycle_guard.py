import unittest
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "src" / "plugin" / "TANReverseEvidence.m"


class SnapshotLifecycleGuardTests(unittest.TestCase):
    def test_snapshot_validates_isa_before_object_reads(self):
        source = SOURCE.read_text(encoding="utf-8")

        self.assertIn(
            "TANREValidatedClassForObjectAddress",
            source,
        )
        self.assertIn("objc_getClassList", source)
        self.assertIn("vm_read_overwrite", source)
        self.assertIn("UINT64_C(0x100000000)", source)
        self.assertIn(
            "TANREStripPAC((uintptr_t)classes[index])",
            source,
        )
        self.assertIn("对象头无效或生命周期已结束", source)
        self.assertNotIn("object_getClass(object)", source)
        self.assertNotIn("object_getIvar(object", source)

    def test_replica_versions_match(self):
        root = Path(__file__).resolve().parents[1]
        control = (root / "control").read_text(encoding="utf-8")
        sys_path = str(Path(__file__).resolve().parent / "support")
        import sys as _sys
        _sys.path.insert(0, sys_path)
        from daemon_source import daemon_source
        daemon = daemon_source(root)
        control_version = re.search(r"^Version: (\S+)$", control, re.MULTILINE)
        daemon_version = re.search(r'gVersion = @"([^"\n]+)"', daemon)
        self.assertIsNotNone(control_version)
        self.assertIsNotNone(daemon_version)
        self.assertEqual(control_version.group(1), daemon_version.group(1))


if __name__ == "__main__":
    unittest.main()

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from odebug_settings_image_identity import SCHEMA, validate

ORIGINAL = "/var/fixture/Original.bundle/Prefs"
CANDIDATE = "/var/fixture/Candidate.bundle/Prefs"


def receipt(role, path):
    # 合成回合可以复用同一个 PID；回合与采样须分别绑定。
    binding = dict(runID=role + "-test", role=role, deviceID="fixture-device",
                   bootSessionID="fixture-boot", PreferencesPID=123)
    image = dict(path=path, runtimeImageSha256="a" * 64, loadedPrefsSha256="b" * 64)
    return dict(schema=SCHEMA, source="application-self-diagnostic", **binding, imageSample=dict(
        **binding, complete=True, images=[image, {"path": "/System/Unrelated"}]))


class SettingsImageIdentityTests(unittest.TestCase):
    def setUp(self):
        self.original = receipt("original", ORIGINAL)
        self.candidate = receipt("candidate", CANDIDATE)

    def errors(self):
        return validate(self.original, self.candidate, ORIGINAL, CANDIDATE)

    def test_consistent(self):
        self.assertEqual(self.errors(), [])

    def test_file_inventory_cannot_substitute_for_self_report(self):
        self.candidate["source"] = "package-files"
        self.assertTrue(self.errors())

    def test_co_load_under_var_alias(self):
        self.original["imageSample"]["images"].append({"path": "/private" + CANDIDATE})
        self.assertIn("original: other Prefs present", self.errors())

    def test_complete_and_present(self):
        self.original["imageSample"]["complete"] = False
        self.assertTrue(self.errors())
        self.original["imageSample"]["complete"] = True
        self.original["imageSample"]["images"] = []
        self.assertTrue(self.errors())

    def test_swapped_role_or_replayed_sample(self):
        self.original["role"] = "candidate"
        self.assertTrue(self.errors())
        self.original["role"] = "original"
        self.candidate["imageSample"] = self.original["imageSample"]
        self.assertTrue(self.errors())

    def test_unknown_digest_or_wrong_pid(self):
        self.original["imageSample"]["images"][0]["runtimeImageSha256"] = "UNKNOWN"
        self.assertTrue(self.errors())
        self.candidate["imageSample"]["PreferencesPID"] = 321
        self.assertIn("candidate: image sample does not match PreferencesPID", self.errors())

    def test_reused_run_or_different_boot(self):
        self.candidate["runID"] = self.original["runID"]
        self.candidate["imageSample"]["runID"] = self.original["runID"]
        self.assertIn("duplicate runID", self.errors())
        self.candidate["bootSessionID"] = "other"
        self.candidate["imageSample"]["bootSessionID"] = "other"
        self.assertIn("rounds differ on bootSessionID", self.errors())


if __name__ == "__main__":
    unittest.main()

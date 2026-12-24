from copy import deepcopy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from odebug_springboard_image_identity import validate_round


class SpringBoardIdentityTests(unittest.TestCase):
    def setUp(self):
        self.binding = dict(
            role="candidate", runID="round-1", deviceID="fixture", SpringBoardPID=101,
            bootSessionID="81B352A2-E7CC-4BF8-B6B1-352053285055",
        )
        self.target = dict(
            path="/var/jb/usr/lib/TweakInject/TrollOpenJBReplica.dylib",
            uuid="4D54C262-7EB9-4328-89A9-7E1F553EC844",
            loadedFileSha256="a" * 64, runtimeImageSha256="b" * 64,
        )
        self.expected = {**self.binding, **self.target}
        self.samples = [
            dict(
                **self.binding, schema="odebug-springboard-image-identity-v1",
                source="application-self-diagnostic",
                imageSample=dict(
                    **self.binding, complete=True, imageCount=2, sampledAtUptime=100 + i,
                    runtimeHashScope="mapped-mach-o-text-filesize-v1",
                    images=[dict(self.target), {"path": "/System/Library/other"}],
                ),
            )
            for i in range(3)
        ]

    def test_compatible_round(self):
        self.assertEqual(validate_round(self.samples, self.expected), [])

    def test_cross_pid_wrong_role_and_truncated(self):
        for key, value in (("SpringBoardPID", 102), ("role", "original"),
                           ("imageCount", 600), ("complete", False), ("sampledAtUptime", 100)):
            altered = deepcopy(self.samples)
            altered[1]["imageSample"][key] = value
            self.assertTrue(validate_round(altered, self.expected), key)

    def test_other_module_and_unexpected_runtime_hash(self):
        altered = deepcopy(self.samples)
        altered[1]["imageSample"]["images"][1]["path"] = "/var/jb/TrollOpenKeyboard.dylib"
        self.assertTrue(validate_round(altered, self.expected))
        altered = deepcopy(self.samples)
        altered[1]["imageSample"]["images"][0]["runtimeImageSha256"] = "c" * 64
        self.assertTrue(validate_round(altered, self.expected))


if __name__ == "__main__":
    unittest.main()

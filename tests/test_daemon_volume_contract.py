#!/usr/bin/env python3
"""Contracts for loading the dyld-cache-backed system volume controller."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class DaemonVolumeContractTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = (ROOT / "src/daemon/ODDaemonCapabilities.m").read_text()
        start = self.source.index("static id ODDaemonAVSystemController(void)")
        self.helper = self.source[start:self.source.index("static ODResult *ODCap_get_volume", start)]
        get_start = self.source.index("static ODResult *ODCap_get_volume")
        self.get = self.source[get_start:self.source.index("static ODResult *ODCap_set_volume", get_start)]
        set_start = self.source.index("static ODResult *ODCap_set_volume")
        self.set = self.source[set_start:self.source.index("static ODResult *ODCap_debug_net", set_start)]

    def test_controller_image_is_loaded_lazily_before_class_lookup(self) -> None:
        self.assertIn("dispatch_once(&onceToken", self.helper)
        load = self.helper.index("dlopen", self.helper.index("if (!objc_getClass(\"AVSystemController\"))"))
        self.assertLess(load, self.helper.rindex('Class cls = objc_getClass("AVSystemController")'))
        self.assertIn("RTLD_LAZY | RTLD_GLOBAL", self.helper)
        self.assertIn("AVFAudio.framework/AVFAudio", self.helper)
        self.assertIn("AVFoundation.framework/AVFoundation", self.helper)
        self.assertIn("respondsToSelector:@selector(sharedAVSystemController)", self.helper)

    def test_get_volume_requires_success_and_a_finite_value(self) -> None:
        self.assertIn("float volume = NAN", self.get)
        self.assertIn("if (!signature) return [ODResult error:ODCodeUnavailable", self.get)
        self.assertIn("strcmp(signature.methodReturnType, @encode(BOOL)) == 0", self.get)
        self.assertIn("[invocation getReturnValue:&ok]", self.get)
        failure = self.get.index("if (!ok || !isfinite(volume))")
        clamp = self.get.index("MAX(0.0f, MIN(1.0f, volume))")
        self.assertLess(failure, clamp)
        self.assertIn("ODCodeFailed", self.get[failure:clamp])

    def test_set_volume_checks_signature_and_return_value(self) -> None:
        self.assertIn("if (!signature) return [ODResult error:ODCodeUnavailable", self.set)
        self.assertIn("strcmp(signature.methodReturnType, @encode(BOOL)) == 0", self.set)
        self.assertIn("if (!ok) return [ODResult error:ODCodeFailed", self.set)
        self.assertIn("return [ODResult okWithMessage:", self.set)


if __name__ == "__main__":
    unittest.main()

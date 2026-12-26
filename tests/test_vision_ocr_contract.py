import pathlib
import plistlib
import subprocess
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]


class VisionOCRContractTests(unittest.TestCase):
    def read(self, relative):
        return (ROOT / relative).read_text(encoding="utf-8")

    def test_worker_hands_vision_an_explicit_bgra_buffer(self):
        source = self.read("ocr-worker/VisionOCR.mm")
        self.assertIn("#import <CoreVideo/CoreVideo.h>", source)
        self.assertIn("kCVPixelFormatType_32BGRA", source)
        self.assertIn("kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little", source)
        self.assertIn("CVPixelBufferLockBaseAddress(pixels, 0)", source)
        self.assertIn("CVPixelBufferUnlockBaseAddress(pixels, 0)", source)
        self.assertIn("initWithCVPixelBuffer:pixels", source)
        self.assertNotIn("initWithCGImage:", source)
        self.assertNotIn("kCVPixelFormatType_420YpCbCr8BiPlanarFullRange", source)
        self.assertIn("CVReturn status = CVPixelBufferCreate", source)
        self.assertIn("unable to allocate BGRA pixel buffer", source)
        # A lock or drawing failure releases the buffer on every path.
        self.assertIn("status != kCVReturnSuccess) {\n        CVPixelBufferRelease(pixels);", source)
        self.assertIn("if (!drawn || unlockStatus != kCVReturnSuccess) {\n        CVPixelBufferRelease(pixels);", source)
        self.assertIn("CVPixelBufferRelease(pixels);\n        if (!ok || visionError)", source)
        self.assertIn("CoreVideo", self.read("ocr-worker/Makefile"))

    def test_build_hook_always_invokes_incremental_worker_make(self):
        script = self.read("tools/stage_ocr_worker.sh")
        self.assertNotIn('if [ ! -x "$WORKER_BIN" ]; then\n    "$MAKE_BIN"', script)
        self.assertIn('env THEOS_PROJECT_DIR="$WORKER_DIR" THEOS_STAGING_DIR="$WORKER_DIR/.theos/_"', script)
        self.assertIn('"$MAKE_BIN" -C "$WORKER_DIR" THEOS_PROJECT_DIR="$WORKER_DIR"', script)
        self.assertIn('FINALPACKAGE=1 DEBUG=0 ARCHS=arm64', script)
        result = subprocess.run(["bash", "-n", str(ROOT / "tools/stage_ocr_worker.sh")],
                                text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_worker_entitlements_allow_only_the_vision_io_kit_clients(self):
        # Device logs: Vision's IOSurface allocation failed because the kernel denied
        # IOSurfaceRootUserClient, AGXDeviceUserClient and AppleJPEGDriverUserClient.
        with (ROOT / "ocr-worker/entitlements.plist").open("rb") as handle:
            entitlements = plistlib.load(handle)
        self.assertEqual(
            set(entitlements["com.apple.security.iokit-user-client-class"]),
            {"IOSurfaceRootUserClient", "AGXDeviceUserClient", "AppleJPEGDriverUserClient"},
        )
        self.assertTrue(entitlements["platform-application"])
        self.assertTrue(entitlements["com.apple.private.security.no-sandbox"])
        makefile = self.read("ocr-worker/Makefile")
        self.assertIn("odebug-ocr-worker_CODESIGN_FLAGS = -Sentitlements.plist", makefile)
        hook = self.read("tools/stage_ocr_worker.sh")
        self.assertIn('ENTITLEMENTS_HASH="$(shasum -a 256 "$ENTITLEMENTS"', hook)
        self.assertIn('[ "$(cat "$ENTITLEMENTS_STAMP")" != "$ENTITLEMENTS_HASH" ]', hook)
        self.assertIn('rm -f "$WORKER_DIR/.theos/obj/arm64/$WORKER_NAME" "$WORKER_BIN"', hook)


if __name__ == "__main__":
    unittest.main()

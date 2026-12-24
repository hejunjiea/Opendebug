#!/usr/bin/env python3

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_re_image_diff.py"


def write_bmp(path: Path, width: int, height: int, changed: tuple[int, int] | None = None):
    import struct

    stride = ((width * 24 + 31) // 32) * 4
    pixels = bytearray(stride * height)
    for y in range(height):
        for x in range(width):
            color = (30, 60, 90) if changed != (x, y) else (200, 10, 20)
            red, green, blue = color
            index = (height - 1 - y) * stride + x * 3
            pixels[index:index + 3] = bytes((blue, green, red))
    header = bytearray(54)
    header[:2] = b"BM"
    struct.pack_into("<I", header, 2, 54 + len(pixels))
    struct.pack_into("<I", header, 10, 54)
    struct.pack_into("<I", header, 14, 40)
    struct.pack_into("<i", header, 18, width)
    struct.pack_into("<i", header, 22, height)
    struct.pack_into("<HH", header, 26, 1, 24)
    struct.pack_into("<I", header, 34, len(pixels))
    path.write_bytes(header + pixels)


class ImageDiffTests(unittest.TestCase):
    def test_pixel_difference(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original = root / "original.bmp"
            replica = root / "replica.bmp"
            report = root / "report.json"
            overlay = root / "overlay.bmp"
            write_bmp(original, 8, 6)
            write_bmp(replica, 8, 6, changed=(3, 2))
            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    str(original),
                    str(replica),
                    "--out",
                    str(report),
                    "--overlay",
                    str(overlay),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 1, result.stderr)
            value = json.loads(report.read_text())
            self.assertEqual(value["status"], "different")
            self.assertEqual(value["changedPixels"], 1)
            self.assertEqual(value["boundingBox"], {"x": 3, "y": 2, "width": 1, "height": 1})
            self.assertTrue(overlay.exists())

    def test_rejects_pixel_offset_inside_bmp_header(self):
        import struct

        with tempfile.TemporaryDirectory() as directory:
            original = Path(directory) / "original.bmp"
            replica = Path(directory) / "replica.bmp"
            write_bmp(original, 1, 1)
            write_bmp(replica, 1, 1, changed=(0, 0))
            for path in (original, replica):
                data = bytearray(path.read_bytes())
                struct.pack_into("<I", data, 10, 0)
                path.write_bytes(data)
            result = subprocess.run(
                [sys.executable, "-B", str(TOOL), str(original), str(replica)],
                capture_output=True, text=True, timeout=5,
            )
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertIn("overlaps BMP headers", result.stderr)
            self.assertEqual(result.stdout, "")

    def test_crop_coordinates_and_dimensions(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            a, b = root / "a.bmp", root / "b.bmp"
            def run(*args):
                result = subprocess.run([sys.executable, "-B", str(TOOL), str(a), str(b), *args], capture_output=True, text=True)
                return result, json.loads(result.stdout)
            write_bmp(a, 8, 6)
            write_bmp(b, 8, 6, changed=(3, 2))
            result, value = run("--crop", "2,1,4,3")
            self.assertEqual(result.returncode, 1)
            self.assertEqual(value["boundingBox"], {"x": 1, "y": 1, "width": 1, "height": 1})
            self.assertEqual(value["originalBoundingBox"], {"x": 3, "y": 2, "width": 1, "height": 1})
            self.assertEqual(value["replicaBoundingBox"], value["originalBoundingBox"])
            self.assertEqual(value["originalCrop"], {"x": 2, "y": 1, "width": 4, "height": 3})
            self.assertEqual(value["replicaCrop"], value["originalCrop"])
            write_bmp(b, 9, 7)
            result, value = run("--crop", "2,1,4,3")
            self.assertEqual(result.returncode, 1)
            self.assertEqual(value["status"], "different")
            self.assertEqual(value["comparisonStatus"], "match")
            self.assertFalse(value["dimensionsMatch"])
            self.assertEqual(value["originalSize"], {"width": 8, "height": 6})
            self.assertEqual(value["replicaSize"], {"width": 9, "height": 7})
            self.assertIsNone(value["originalBoundingBox"])
            result, value = run()
            self.assertEqual(result.returncode, 1)
            self.assertEqual(value["comparisonStatus"], "not-comparable")
            write_bmp(b, 8, 6)
            result, value = run()
            self.assertEqual(result.returncode, 0)
            self.assertEqual(value["originalCrop"], {"x": 0, "y": 0, "width": 8, "height": 6})
            self.assertEqual(value["comparisonScope"], "full-image")


if __name__ == "__main__":
    unittest.main()

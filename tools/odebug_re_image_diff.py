#!/usr/bin/env python3
"""Compare two screenshots and report pixel differences without auto-approving."""

from __future__ import annotations

import argparse
import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any


def convert_to_bmp(path: Path, destination: Path) -> None:
    if path.suffix.lower() == ".bmp":
        destination.write_bytes(path.read_bytes())
        return
    result = subprocess.run(
        ["sips", "-s", "format", "bmp", str(path), "--out", str(destination)],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise ValueError(f"could not convert {path}: {result.stderr.strip()}")


def read_bmp(path: Path) -> tuple[int, int, list[tuple[int, int, int]]]:
    data = path.read_bytes()
    if len(data) < 54 or data[:2] != b"BM":
        raise ValueError(f"unsupported BMP: {path}")
    pixel_offset = struct.unpack_from("<I", data, 10)[0]
    dib_size = struct.unpack_from("<I", data, 14)[0]
    if dib_size < 40:
        raise ValueError(f"unsupported BMP DIB header: {path}")
    # 像素必须位于完整文件头和声明的 DIB 头之后，避免把头字段当作图像。
    header_end = 14 + dib_size
    if header_end > len(data):
        raise ValueError(f"truncated BMP DIB header: {path}")
    if pixel_offset < header_end:
        raise ValueError(f"BMP pixel data overlaps BMP headers: {path}")
    width = struct.unpack_from("<i", data, 18)[0]
    signed_height = struct.unpack_from("<i", data, 22)[0]
    planes, bits = struct.unpack_from("<HH", data, 26)
    compression = struct.unpack_from("<I", data, 30)[0]
    if planes != 1 or width <= 0 or signed_height == 0:
        raise ValueError(f"invalid BMP dimensions: {path}")
    if bits not in (24, 32) or compression not in (0, 3):
        raise ValueError(f"unsupported BMP pixel format: {bits}bpp compression={compression}")

    height = abs(signed_height)
    top_down = signed_height < 0
    stride = ((width * bits + 31) // 32) * 4
    required = pixel_offset + stride * height
    if len(data) < required:
        raise ValueError(f"truncated BMP pixel data: {path}")

    pixels: list[tuple[int, int, int]] = []
    for y in range(height):
        source_y = y if top_down else height - 1 - y
        row = pixel_offset + source_y * stride
        for x in range(width):
            index = row + x * (bits // 8)
            blue, green, red = data[index:index + 3]
            pixels.append((red, green, blue))
    return width, height, pixels


def crop_pixels(
    width: int,
    height: int,
    pixels: list[tuple[int, int, int]],
    crop: tuple[int, int, int, int] | None,
) -> tuple[int, int, list[tuple[int, int, int]]]:
    if crop is None:
        return width, height, pixels
    x, y, crop_width, crop_height = crop
    if x < 0 or y < 0 or crop_width <= 0 or crop_height <= 0:
        raise ValueError("crop values must describe a positive rectangle")
    if x + crop_width > width or y + crop_height > height:
        raise ValueError("crop rectangle exceeds image dimensions")
    result: list[tuple[int, int, int]] = []
    for row in range(y, y + crop_height):
        start = row * width + x
        result.extend(pixels[start:start + crop_width])
    return crop_width, crop_height, result


def write_bmp(path: Path, width: int, height: int,
              pixels: list[tuple[int, int, int]]) -> None:
    stride = ((width * 24 + 31) // 32) * 4
    pixel_bytes = bytearray(stride * height)
    for y in range(height):
        source_y = height - 1 - y
        destination_row = y * stride
        source_row = source_y * width
        for x in range(width):
            red, green, blue = pixels[source_row + x]
            index = destination_row + x * 3
            pixel_bytes[index:index + 3] = bytes((blue, green, red))
    file_size = 54 + len(pixel_bytes)
    header = bytearray(54)
    header[0:2] = b"BM"
    struct.pack_into("<I", header, 2, file_size)
    struct.pack_into("<I", header, 10, 54)
    struct.pack_into("<I", header, 14, 40)
    struct.pack_into("<i", header, 18, width)
    struct.pack_into("<i", header, 22, height)
    struct.pack_into("<HH", header, 26, 1, 24)
    struct.pack_into("<I", header, 34, len(pixel_bytes))
    path.write_bytes(header + pixel_bytes)


def parse_crop(value: str) -> tuple[int, int, int, int]:
    try:
        parts = [int(item) for item in value.split(",")]
    except ValueError:
        raise argparse.ArgumentTypeError("crop must be x,y,width,height") from None
    if len(parts) != 4:
        raise argparse.ArgumentTypeError("crop must be x,y,width,height")
    return parts[0], parts[1], parts[2], parts[3]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", type=Path)
    parser.add_argument("replica", type=Path)
    parser.add_argument("--crop", type=parse_crop)
    parser.add_argument("--threshold", type=int, default=0,
                        help="per-channel delta required to count a pixel, 0-255")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--overlay", type=Path)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    if not 0 <= args.threshold <= 255:
        print("error: threshold must be between 0 and 255", file=sys.stderr)
        return 2
    try:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            original_bmp = root / "original.bmp"
            replica_bmp = root / "replica.bmp"
            convert_to_bmp(args.original, original_bmp)
            convert_to_bmp(args.replica, replica_bmp)
            original_width, original_height, original_pixels = read_bmp(original_bmp)
            replica_width, replica_height, replica_pixels = read_bmp(replica_bmp)
            # 在裁剪前保留原图几何，避免相同 ROI 掩盖屏幕尺寸差异。
            original_size = {"width": original_width, "height": original_height}
            replica_size = {"width": replica_width, "height": replica_height}
            dimensions_match = original_size == replica_size
            def rectangle(width, height):
                x, y, w, h = args.crop or (0, 0, width, height)
                return {"x": x, "y": y, "width": w, "height": h}
            original_crop = rectangle(original_width, original_height)
            replica_crop = rectangle(replica_width, replica_height)
            original_width, original_height, original_pixels = crop_pixels(
                original_width, original_height, original_pixels, args.crop
            )
            replica_width, replica_height, replica_pixels = crop_pixels(
                replica_width, replica_height, replica_pixels, args.crop
            )
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    if (original_width, original_height) != (replica_width, replica_height):
        print("error: image dimensions differ", file=sys.stderr)
        report = {"status": "different", "dimensionsMatch": False,
                  "originalSize": original_size, "replicaSize": replica_size,
                  "originalCrop": original_crop, "replicaCrop": replica_crop,
                  "comparisonScope": "full-image", "comparisonStatus": "not-comparable",
                  "originalBoundingBox": None, "replicaBoundingBox": None}
        encoded = json.dumps(report, indent=2, sort_keys=True) + "\n"
        if args.out:
            args.out.parent.mkdir(parents=True, exist_ok=True)
            args.out.write_text(encoded, encoding="utf-8")
        print(encoded, end="")
        return 1

    changed = 0
    total_absolute_error = 0
    min_x, min_y = original_width, original_height
    max_x = max_y = -1
    overlay: list[tuple[int, int, int]] = []
    for index, (original, replica) in enumerate(zip(original_pixels, replica_pixels)):
        deltas = [abs(a - b) for a, b in zip(original, replica)]
        total_absolute_error += sum(deltas)
        if max(deltas) > args.threshold:
            changed += 1
            x = index % original_width
            y = index // original_width
            min_x, min_y = min(min_x, x), min(min_y, y)
            max_x, max_y = max(max_x, x), max(max_y, y)
            overlay.append((255, 0, 0))
        else:
            average = sum(replica) // 3
            overlay.append((average, average, average))

    total = original_width * original_height
    if changed:
        bounding_box: dict[str, int] | None = {
            "x": min_x, "y": min_y,
            "width": max_x - min_x + 1,
            "height": max_y - min_y + 1,
        }
    else:
        bounding_box = None
    # 旧边界框仍相对于 ROI；新增字段可直接复定位到各自原图。
    def source_box(crop):
        if bounding_box is None:
            return None
        return {**bounding_box, "x": bounding_box["x"] + crop["x"],
                "y": bounding_box["y"] + crop["y"]}
    report: dict[str, Any] = {
        "originalSize": original_size,
        "replicaSize": replica_size,
        "dimensionsMatch": dimensions_match,
        "originalCrop": original_crop,
        "replicaCrop": replica_crop,
        "originalBoundingBox": source_box(original_crop),
        "replicaBoundingBox": source_box(replica_crop),
        "comparisonScope": "roi" if args.crop else "full-image",
        "comparisonStatus": "different" if changed else "match",
        "status": "different" if changed or not dimensions_match else "match",
        "width": original_width,
        "height": original_height,
        "threshold": args.threshold,
        "changedPixels": changed,
        "totalPixels": total,
        "changedRatio": changed / total if total else 0,
        "meanAbsoluteError": total_absolute_error / (total * 3) if total else 0,
        "boundingBox": bounding_box,
    }
    encoded = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(encoded, encoding="utf-8")
    print(encoded, end="")
    if args.overlay:
        args.overlay.parent.mkdir(parents=True, exist_ok=True)
        write_bmp(args.overlay, original_width, original_height, overlay)
    return 0 if changed == 0 and dimensions_match else 1


if __name__ == "__main__":
    raise SystemExit(main())

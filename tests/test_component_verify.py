#!/usr/bin/env python3

import importlib.util
import io
import json
import struct
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
TOOL = ROOT / "tools" / "odebug_component_verify.py"

SPEC = (
    importlib.util.spec_from_file_location("odebug_component_verify", TOOL)
    if TOOL.exists()
    else None
)
if SPEC is None or SPEC.loader is None:
    MODULE = None
else:
    MODULE = importlib.util.module_from_spec(SPEC)
    sys.modules[SPEC.name] = MODULE
    SPEC.loader.exec_module(MODULE)


CPU_TYPE_ARM64 = 0x0100000C
CPU_SUBTYPE_ARM64_ALL = 0
CPU_SUBTYPE_ARM64E = 0x80000002
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D

SECTION_HEADER_OFFSET = 32 + 72
TEXT_HEADER_OFFSET = SECTION_HEADER_OFFSET
SEGMENT_NAME_PADDING_OFFSET = TEXT_HEADER_OFFSET + 24
TEXT_FILE_OFFSET = 0x200
TEXT_SIZE = 16
SIGNATURE_FILE_OFFSET = 0x220
SIGNATURE_SIZE = 32


def make_thin(
    *,
    cpusubtype: int = CPU_SUBTYPE_ARM64E,
    marker: bytes = b"\0" * 8,
    code_byte: int = 0xAA,
    signature_byte: int = 0xCC,
    signature_size: int = SIGNATURE_SIZE,
) -> bytes:
    command_bytes = 72 + 80 + 72 + 16
    signature_end = SIGNATURE_FILE_OFFSET + signature_size
    data = bytearray(signature_end)

    struct.pack_into(
        "<IiIIIIII",
        data,
        0,
        0xFEEDFACF,
        CPU_TYPE_ARM64,
        cpusubtype,
        3,
        3,
        command_bytes,
        0,
        0,
    )

    command_offset = 32
    struct.pack_into(
        "<II16sQQQQiiII",
        data,
        command_offset,
        LC_SEGMENT_64,
        72 + 80,
        b"__TEXT",
        0,
        TEXT_FILE_OFFSET + TEXT_SIZE,
        0,
        TEXT_FILE_OFFSET + TEXT_SIZE,
        7,
        5,
        1,
        0,
    )

    section_offset = command_offset + 72
    struct.pack_into(
        "<16s16sQQIIIIIIII",
        data,
        section_offset,
        b"__text",
        b"__TEXT\0\0" + marker,
        0,
        TEXT_SIZE,
        TEXT_FILE_OFFSET,
        4,
        0,
        0,
        0,
        0,
        0,
        0,
    )

    linkedit_command_offset = command_offset + 72 + 80
    struct.pack_into(
        "<II16sQQQQiiII",
        data,
        linkedit_command_offset,
        LC_SEGMENT_64,
        72,
        b"__LINKEDIT",
        0,
        0x1000,
        TEXT_FILE_OFFSET,
        signature_end - TEXT_FILE_OFFSET,
        7,
        5,
        0,
        0,
    )

    signature_command_offset = linkedit_command_offset + 72
    struct.pack_into(
        "<IIII",
        data,
        signature_command_offset,
        LC_CODE_SIGNATURE,
        16,
        SIGNATURE_FILE_OFFSET,
        signature_size,
    )

    data[TEXT_FILE_OFFSET:TEXT_FILE_OFFSET + TEXT_SIZE] = bytes([code_byte]) * TEXT_SIZE
    data[SIGNATURE_FILE_OFFSET:signature_end] = (
        bytes([signature_byte]) * signature_size
    )
    return bytes(data)


def make_fat(first: bytes, second: bytes) -> bytes:
    first_offset = 0x1000
    second_offset = 0x2000
    data = bytearray(second_offset + len(second))
    struct.pack_into(">II", data, 0, 0xCAFEBABE, 2)
    struct.pack_into(
        ">IIIII",
        data,
        8,
        CPU_TYPE_ARM64,
        CPU_SUBTYPE_ARM64_ALL,
        first_offset,
        len(first),
        4,
    )
    struct.pack_into(
        ">IIIII",
        data,
        28,
        CPU_TYPE_ARM64,
        CPU_SUBTYPE_ARM64E,
        second_offset,
        len(second),
        4,
    )
    data[first_offset:first_offset + len(first)] = first
    data[second_offset:second_offset + len(second)] = second
    return bytes(data)


def ar_member(name: str, data: bytes) -> bytes:
    header = (
        f"{name + '/':<16}"
        f"{0:<12}"
        f"{0:<6}"
        f"{0:<6}"
        f"{0o100644:<8o}"
        f"{len(data):<10}"
        "`\n"
    ).encode("ascii")
    return header + data + (b"\n" if len(data) % 2 else b"")


def make_deb(
    component: bytes,
    *,
    version: str = "1.2.3",
    component_path: str = "Library/MobileSubstrate/DynamicLibraries/Demo.dylib",
) -> bytes:
    control_tar = io.BytesIO()
    with tarfile.open(fileobj=control_tar, mode="w:gz") as archive:
        for name, content in (
            (
                "./control",
                (
                    "Package: com.example.demo\n"
                    f"Version: {version}\n"
                    "Architecture: iphoneos-arm64e\n"
                ).encode(),
            ),
            ("./postrm", b"#!/bin/sh\n"),
        ):
            info = tarfile.TarInfo(name)
            info.size = len(content)
            info.mode = 0o644
            archive.addfile(info, io.BytesIO(content))

    data_tar = io.BytesIO()
    with tarfile.open(fileobj=data_tar, mode="w:xz") as archive:
        info = tarfile.TarInfo("./" + component_path)
        info.size = len(component)
        info.mode = 0o755
        archive.addfile(info, io.BytesIO(component))

    return b"".join(
        (
            b"!<arch>\n",
            ar_member("debian-binary", b"2.0\n"),
            ar_member("control.tar.gz", control_tar.getvalue()),
            ar_member("data.tar.xz", data_tar.getvalue()),
        )
    )


class ComponentVerifyTests(unittest.TestCase):
    def setUp(self):
        self.assertIsNotNone(MODULE, f"missing component verifier: {TOOL}")

    def test_exact_thin_macho_matches(self):
        package = make_thin()
        device = bytes(package)

        result = MODULE.compare_machos(package, device)

        self.assertTrue(result["exact"])
        self.assertTrue(result["normalized"])
        self.assertEqual(result["status"], "exact")

    def test_runtime_marker_only_changes_normalized_exactness(self):
        package = make_thin()
        device = make_thin(marker=bytes.fromhex("0011223344556677"))

        result = MODULE.compare_machos(package, device)

        self.assertFalse(result["exact"])
        self.assertTrue(result["normalized"])
        self.assertEqual(result["status"], "normalized-match")
        self.assertEqual(result["device"]["runtimeMarkerCount"], 1)
        self.assertEqual(
            result["device"]["runtimeMarkerOffsets"],
            [hex(SEGMENT_NAME_PADDING_OFFSET)],
        )

    def test_code_signature_bytes_are_excluded(self):
        package = make_thin(signature_byte=0xCC)
        device = make_thin(signature_byte=0xDD)

        result = MODULE.compare_machos(package, device)

        self.assertFalse(result["exact"])
        self.assertTrue(result["normalized"])
        self.assertEqual(result["status"], "normalized-match")

    def test_code_signature_size_and_linkedit_filesize_are_excluded(self):
        package = make_thin(signature_size=32)
        device = make_thin(signature_size=40)

        result = MODULE.compare_machos(package, device)

        self.assertFalse(result["exact"])
        self.assertTrue(result["normalized"])
        self.assertEqual(result["status"], "normalized-match")

    def test_business_text_byte_change_remains_different(self):
        package = make_thin(code_byte=0xAA)
        device = make_thin(code_byte=0xAB)

        result = MODULE.compare_machos(package, device)

        self.assertFalse(result["exact"])
        self.assertFalse(result["normalized"])
        self.assertEqual(result["status"], "different")

    def test_fat_macho_parses_each_slice_and_normalizes_marker(self):
        package = make_fat(
            make_thin(cpusubtype=CPU_SUBTYPE_ARM64_ALL),
            make_thin(cpusubtype=CPU_SUBTYPE_ARM64E),
        )
        device = make_fat(
            make_thin(cpusubtype=CPU_SUBTYPE_ARM64_ALL),
            make_thin(
                cpusubtype=CPU_SUBTYPE_ARM64E,
                marker=bytes.fromhex("8899AABBCCDDEEFF"),
                signature_size=40,
            ),
        )

        result = MODULE.compare_machos(package, device)

        self.assertEqual(result["package"]["format"], "fat")
        self.assertEqual(result["device"]["architectures"], ["arm64", "arm64e"])
        self.assertFalse(result["exact"])
        self.assertTrue(result["normalized"])
        self.assertEqual(result["status"], "normalized-match")

    def test_deb_and_device_directory_report_version_and_timestamp(self):
        package_component = make_thin()
        device_component = make_thin(marker=bytes.fromhex("1020304050607080"))
        component_path = "Library/MobileSubstrate/DynamicLibraries/Demo.dylib"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            deb_path = root / "demo.deb"
            deb_path.write_bytes(
                make_deb(package_component, component_path=component_path)
            )
            device_root = root / "device"
            destination = device_root / component_path
            destination.parent.mkdir(parents=True)
            destination.write_bytes(device_component)

            result = subprocess.run(
                [
                    sys.executable,
                    str(TOOL),
                    "--deb",
                    str(deb_path),
                    "--device-dir",
                    str(device_root),
                ],
                capture_output=True,
                text=True,
            )

        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertEqual(report["package"]["version"], "1.2.3")
        self.assertTrue(report["generatedAt"].endswith("Z"))
        self.assertEqual(report["summary"]["normalizedMatch"], 1)
        self.assertFalse(report["components"][0]["comparison"]["exact"])
        self.assertTrue(report["components"][0]["comparison"]["normalized"])


if __name__ == "__main__":
    unittest.main()

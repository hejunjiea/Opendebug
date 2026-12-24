#!/usr/bin/env python3
"""Compare Mach-O components in a DEB with read-only device copies.

The network mode only issues authenticated HTTP GET requests. It never writes
to the device. Device trees may be supplied as a mounted jbroot, a component
directory, or a JSON HTTP configuration:

{
  "baseUrl": "http://172.20.10.1:8099",
  "remoteRoot": "/private/var/containers/Bundle/Application/.jbroot-...",
  "headers": {"Authorization": "Bearer ..."},
  "componentUrls": {
    "Library/MobileSubstrate/DynamicLibraries/ODebug.dylib": "http://..."
  },
  "urlTemplate": "{base}/{path}",
  "timeout": 10
}

roothide rewrites eight padding bytes in each matching __TEXT,__text section
header at runtime. Normalized hashes zero those bytes, canonicalize
LC_CODE_SIGNATURE fields, and omit the code-signature payload.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import lzma
import os
import struct
import sys
import tarfile
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from typing import Any, Iterable

try:
    from ios_package_preflight import parse_control
except ImportError:  # Allows importing this file as tools.odebug_component_verify.
    from tools.ios_package_preflight import parse_control


SCHEMA = "odebug-component-verify-v1"
NORMALIZATION_DOMAIN = b"ODEBUG-MACHO-NORMALIZED-V1\0"

MH_MAGIC = 0xFEEDFACE
MH_CIGAM = 0xCEFAEDFE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE

FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA

LC_SEGMENT = 0x01
LC_SEGMENT_64 = 0x19
LC_CODE_SIGNATURE = 0x1D

CPU_ARCH_ABI64 = 0x01000000
CPU_ARCH_ABI64_32 = 0x02000000
CPU_TYPE_X86 = 7
CPU_TYPE_X86_64 = CPU_TYPE_X86 | CPU_ARCH_ABI64
CPU_TYPE_ARM = 12
CPU_TYPE_ARM64 = CPU_TYPE_ARM | CPU_ARCH_ABI64
CPU_TYPE_ARM64_32 = CPU_TYPE_ARM | CPU_ARCH_ABI64_32
CPU_SUBTYPE_MASK = 0x00FFFFFF
CPU_SUBTYPE_ARM64E = 2

RUNTIME_MARKER_SIZE = 8
RUNTIME_MARKER_RELATIVE_OFFSET = 24


class VerifyError(ValueError):
    """Raised for malformed packages, device configurations, or Mach-O files."""


@dataclass(frozen=True)
class MachOSlice:
    file_offset: int
    size: int
    header_offset: int
    endian: str
    is_64: bool
    cputype: int
    cpusubtype: int
    ncmds: int
    sizeofcmds: int


@dataclass(frozen=True)
class TextSection:
    marker_offset: int
    marker: bytes


@dataclass(frozen=True)
class CodeSignature:
    command_offset: int
    data_offset: int
    data_size: int

    @property
    def payload_range(self) -> tuple[int, int]:
        return self.data_offset, self.data_offset + self.data_size


@dataclass(frozen=True)
class Segment:
    name: bytes
    command_offset: int
    file_offset: int
    file_size: int
    file_size_field_offset: int
    file_size_field_width: int


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def utc_timestamp(seconds: float | None = None) -> str:
    if seconds is None:
        moment = datetime.now(timezone.utc)
    else:
        moment = datetime.fromtimestamp(seconds, timezone.utc)
    return moment.isoformat(timespec="seconds").replace("+00:00", "Z")


def is_macho(data: bytes) -> bool:
    if len(data) < 4:
        return False
    magic = struct.unpack(">I", data[:4])[0]
    return magic in {
        MH_MAGIC,
        MH_CIGAM,
        MH_MAGIC_64,
        MH_CIGAM_64,
        FAT_MAGIC,
        FAT_CIGAM,
        FAT_MAGIC_64,
        FAT_CIGAM_64,
    }


def _read_u32(data: bytes, offset: int, endian: str, context: str) -> int:
    if offset < 0 or offset + 4 > len(data):
        raise VerifyError(f"truncated {context} at offset {offset:#x}")
    return struct.unpack_from(f"{endian}I", data, offset)[0]


def _fat_header(data: bytes) -> tuple[list[MachOSlice], str]:
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        endian = ">"
    else:
        endian = "<"
    is_64 = magic in (FAT_MAGIC_64, FAT_CIGAM_64)
    if len(data) < 8:
        raise VerifyError("truncated fat Mach-O header")
    count = struct.unpack_from(f"{endian}I", data, 4)[0]
    if count <= 0 or count > 4096:
        raise VerifyError(f"invalid fat Mach-O architecture count: {count}")
    entry_size = 32 if is_64 else 20
    table_end = 8 + count * entry_size
    if table_end > len(data):
        raise VerifyError("truncated fat Mach-O architecture table")

    slices: list[MachOSlice] = []
    for index in range(count):
        entry = 8 + index * entry_size
        cputype, cpusubtype = struct.unpack_from(f"{endian}II", data, entry)
        if is_64:
            offset, size = struct.unpack_from(f"{endian}QQ", data, entry + 8)
        else:
            offset, size = struct.unpack_from(f"{endian}II", data, entry + 8)
        if offset < table_end or size == 0 or offset + size > len(data):
            raise VerifyError(
                f"fat Mach-O slice {index} has invalid range "
                f"{offset:#x}..{offset + size:#x}"
            )
        slices.append(
            _parse_thin_header(
                data,
                file_offset=offset,
                size=size,
                expected_cputype=cputype,
                expected_cpusubtype=cpusubtype,
            )
        )
    return slices, "fat"


def _thin_magic(data: bytes, offset: int) -> tuple[int, str, bool]:
    if offset + 4 > len(data):
        raise VerifyError("truncated Mach-O magic")
    bytes_magic = data[offset:offset + 4]
    if bytes_magic == b"\xce\xfa\xed\xfe":
        return MH_MAGIC, "<", False
    if bytes_magic == b"\xfe\xed\xfa\xce":
        return MH_MAGIC, ">", False
    if bytes_magic == b"\xcf\xfa\xed\xfe":
        return MH_MAGIC_64, "<", True
    if bytes_magic == b"\xfe\xed\xfa\xcf":
        return MH_MAGIC_64, ">", True
    raise VerifyError(
        f"unsupported Mach-O magic at offset {offset:#x}: {bytes_magic.hex()}"
    )


def _parse_thin_header(
    data: bytes,
    *,
    file_offset: int,
    size: int,
    expected_cputype: int | None = None,
    expected_cpusubtype: int | None = None,
) -> MachOSlice:
    magic, endian, is_64 = _thin_magic(data, file_offset)
    header_size = 32 if is_64 else 28
    if size < header_size or file_offset + size > len(data):
        raise VerifyError(f"truncated Mach-O slice at {file_offset:#x}")
    actual_magic = _read_u32(data, file_offset, endian, "Mach-O header")
    if actual_magic != magic:
        raise VerifyError(f"inconsistent Mach-O magic at {file_offset:#x}")
    cputype, cpusubtype, _, ncmds, sizeofcmds, _, _ = struct.unpack_from(
        f"{endian}IIIIIII", data, file_offset + 4
    )
    if expected_cputype is not None and cputype != expected_cputype:
        raise VerifyError("fat architecture CPU type does not match its Mach-O slice")
    if expected_cpusubtype is not None and cpusubtype != expected_cpusubtype:
        raise VerifyError("fat architecture CPU subtype does not match its Mach-O slice")
    commands_offset = file_offset + header_size
    commands_end = commands_offset + sizeofcmds
    if ncmds > 4096 or commands_end > file_offset + size:
        raise VerifyError(f"invalid Mach-O load-command range at {file_offset:#x}")
    return MachOSlice(
        file_offset=file_offset,
        size=size,
        header_offset=file_offset,
        endian=endian,
        is_64=is_64,
        cputype=cputype,
        cpusubtype=cpusubtype,
        ncmds=ncmds,
        sizeofcmds=sizeofcmds,
    )


def macho_slices(data: bytes) -> tuple[list[MachOSlice], str]:
    if len(data) < 4:
        raise VerifyError("component is too small to be Mach-O")
    magic = struct.unpack_from(">I", data, 0)[0]
    if magic in (FAT_MAGIC, FAT_CIGAM, FAT_MAGIC_64, FAT_CIGAM_64):
        return _fat_header(data)
    return (
        [
            _parse_thin_header(
                data,
                file_offset=0,
                size=len(data),
            )
        ],
        "thin",
    )


def _load_commands(
    data: bytes, macho_slice: MachOSlice
) -> tuple[list[TextSection], list[CodeSignature], list[Segment]]:
    cursor = macho_slice.header_offset + (32 if macho_slice.is_64 else 28)
    limit = cursor + macho_slice.sizeofcmds
    text_sections: list[TextSection] = []
    signatures: list[CodeSignature] = []
    segments: list[Segment] = []

    for command_index in range(macho_slice.ncmds):
        if cursor + 8 > limit:
            raise VerifyError(f"truncated load command {command_index}")
        cmd, cmdsize = struct.unpack_from(f"{macho_slice.endian}II", data, cursor)
        if cmdsize < 8 or cursor + cmdsize > limit:
            raise VerifyError(f"invalid load command {command_index} size: {cmdsize}")

        if cmd == LC_CODE_SIGNATURE:
            if cmdsize < 16:
                raise VerifyError("truncated LC_CODE_SIGNATURE")
            signature_data_offset, signature_data_size = struct.unpack_from(
                f"{macho_slice.endian}II", data, cursor + 8
            )
            if signature_data_size:
                payload_start = macho_slice.file_offset + signature_data_offset
                payload_end = payload_start + signature_data_size
                slice_end = macho_slice.file_offset + macho_slice.size
                if payload_start < macho_slice.file_offset or payload_end > slice_end:
                    raise VerifyError(
                        "LC_CODE_SIGNATURE payload lies outside its Mach-O slice"
                    )
                signatures.append(
                    CodeSignature(
                        command_offset=cursor - macho_slice.file_offset,
                        data_offset=signature_data_offset,
                        data_size=signature_data_size,
                    )
                )

        if cmd == LC_SEGMENT_64 and macho_slice.is_64:
            if cmdsize < 72:
                raise VerifyError("truncated LC_SEGMENT_64")
            segment_name = data[cursor + 8:cursor + 24].rstrip(b"\0")
            segment_file_offset, segment_file_size = struct.unpack_from(
                f"{macho_slice.endian}QQ", data, cursor + 40
            )
            segments.append(
                Segment(
                    name=segment_name,
                    command_offset=cursor - macho_slice.file_offset,
                    file_offset=segment_file_offset,
                    file_size=segment_file_size,
                    file_size_field_offset=48,
                    file_size_field_width=8,
                )
            )
            section_count = struct.unpack_from(
                f"{macho_slice.endian}I", data, cursor + 64
            )[0]
            section_offset = cursor + 72
            section_size = 80
        elif cmd == LC_SEGMENT and not macho_slice.is_64:
            if cmdsize < 56:
                raise VerifyError("truncated LC_SEGMENT")
            segment_name = data[cursor + 8:cursor + 24].rstrip(b"\0")
            segment_file_offset, segment_file_size = struct.unpack_from(
                f"{macho_slice.endian}II", data, cursor + 32
            )
            segments.append(
                Segment(
                    name=segment_name,
                    command_offset=cursor - macho_slice.file_offset,
                    file_offset=segment_file_offset,
                    file_size=segment_file_size,
                    file_size_field_offset=36,
                    file_size_field_width=4,
                )
            )
            section_count = struct.unpack_from(
                f"{macho_slice.endian}I", data, cursor + 48
            )[0]
            section_offset = cursor + 56
            section_size = 68
        else:
            section_count = 0
            section_offset = cursor
            section_size = 0

        if section_count:
            if section_offset + section_count * section_size > cursor + cmdsize:
                raise VerifyError("section table exceeds its segment load command")
            for section_index in range(section_count):
                section_header = section_offset + section_index * section_size
                section_name = data[section_header:section_header + 16].rstrip(b"\0")
                segment_name = data[section_header + 16:section_header + 32]
                # roothide overwrites the final eight bytes of __TEXT's
                # section-level segname padding; these bytes are metadata.
                if (
                    section_name == b"__text"
                    and segment_name[:8] == b"__TEXT\0\0"
                    and segment_name[8:16] != b"\0" * RUNTIME_MARKER_SIZE
                ):
                    marker_relative = (
                        section_header
                        - macho_slice.file_offset
                        + RUNTIME_MARKER_RELATIVE_OFFSET
                    )
                    text_sections.append(
                        TextSection(
                            marker_offset=marker_relative,
                            marker=bytes(segment_name[8:16]),
                        )
                    )
        cursor += cmdsize
    return text_sections, signatures, segments


def architecture_name(cputype: int, cpusubtype: int) -> str:
    subtype = cpusubtype & CPU_SUBTYPE_MASK
    if cputype == CPU_TYPE_ARM64:
        return "arm64e" if subtype == CPU_SUBTYPE_ARM64E else "arm64"
    if cputype == CPU_TYPE_ARM64_32:
        return "arm64_32"
    if cputype == CPU_TYPE_ARM:
        return "arm"
    if cputype == CPU_TYPE_X86_64:
        return "x86_64"
    if cputype == CPU_TYPE_X86:
        return "i386"
    return f"cpu({cputype:#x},{cpusubtype:#x})"


def _without_ranges(
    data: bytes, ranges: Iterable[tuple[int, int]]
) -> tuple[bytes, list[tuple[int, int]]]:
    candidates: list[tuple[int, int]] = []
    for start, end in ranges:
        if start < 0 or end < start or end > len(data):
            raise VerifyError(f"invalid exclusion range {start:#x}..{end:#x}")
        if start == end:
            continue
        candidates.append((start, end))

    cleaned: list[tuple[int, int]] = []
    for start, end in sorted(candidates):
        if cleaned and start <= cleaned[-1][1]:
            previous_start, previous_end = cleaned[-1]
            cleaned[-1] = previous_start, max(previous_end, end)
        else:
            cleaned.append((start, end))

    output = bytearray()
    cursor = 0
    for start, end in cleaned:
        output.extend(data[cursor:start])
        cursor = end
    output.extend(data[cursor:])
    return bytes(output), cleaned


def _inspect_slice(data: bytes, macho_slice: MachOSlice) -> dict[str, Any]:
    text_sections, signatures, segments = _load_commands(data, macho_slice)
    slice_bytes = bytearray(data[macho_slice.file_offset:machoslice_end(macho_slice)])

    runtime_markers: list[dict[str, Any]] = []
    for section in text_sections:
        marker_offset = section.marker_offset
        marker_end = marker_offset + RUNTIME_MARKER_SIZE
        if marker_end > len(slice_bytes):
            raise VerifyError("runtime marker lies outside its Mach-O slice")
        absolute_offset = macho_slice.file_offset + marker_offset
        runtime_markers.append(
            {
                "offset": absolute_offset,
                "value": section.marker.hex(),
            }
        )
        slice_bytes[marker_offset:marker_end] = b"\0" * RUNTIME_MARKER_SIZE

    signature_ranges: list[dict[str, int]] = []
    exclusion_ranges: list[tuple[int, int]] = []
    signature_bytes_by_segment: dict[int, int] = {}
    for signature in signatures:
        command_fields_offset = signature.command_offset + 8
        if command_fields_offset + 8 > len(slice_bytes):
            raise VerifyError("LC_CODE_SIGNATURE command lies outside its slice")
        slice_bytes[command_fields_offset:command_fields_offset + 8] = b"\0" * 8
        payload_start, payload_end = signature.payload_range
        exclusion_ranges.append((payload_start, payload_end))
        for segment_index, segment in enumerate(segments):
            segment_end = segment.file_offset + segment.file_size
            if (
                segment.name == b"__LINKEDIT"
                and segment.file_offset <= payload_start < segment_end
            ):
                signature_bytes_by_segment[segment_index] = (
                    signature_bytes_by_segment.get(segment_index, 0)
                    + signature.data_size
                )
                break
        signature_ranges.append(
            {
                "offset": macho_slice.file_offset + payload_start,
                "size": signature.data_size,
            }
        )

    # A code-signature length change updates __LINKEDIT filesize too. Remove
    # the signature contribution before hashing so re-signing remains neutral.
    adjusted_linkedit_segments: list[dict[str, Any]] = []
    for segment_index, signature_bytes in signature_bytes_by_segment.items():
        segment = segments[segment_index]
        normalized_file_size = max(0, segment.file_size - signature_bytes)
        field_offset = segment.command_offset + segment.file_size_field_offset
        field_end = field_offset + segment.file_size_field_width
        if field_end > len(slice_bytes):
            raise VerifyError("segment filesize field lies outside its slice")
        format_code = "Q" if segment.file_size_field_width == 8 else "I"
        struct.pack_into(
            f"{macho_slice.endian}{format_code}",
            slice_bytes,
            field_offset,
            normalized_file_size,
        )
        adjusted_linkedit_segments.append(
            {
                "name": segment.name.decode("ascii", errors="replace"),
                "originalFileSize": segment.file_size,
                "normalizedFileSize": normalized_file_size,
            }
        )

    normalized_slice, merged_ranges = _without_ranges(
        bytes(slice_bytes), exclusion_ranges
    )
    marker_offsets = [item["offset"] for item in runtime_markers]
    return {
        "architecture": architecture_name(
            macho_slice.cputype, macho_slice.cpusubtype
        ),
        "cputype": macho_slice.cputype,
        "cpusubtype": macho_slice.cpusubtype,
        "fileOffset": macho_slice.file_offset,
        "size": macho_slice.size,
        "normalizedSha256": sha256_bytes(normalized_slice),
        "runtimeMarkerCount": len(runtime_markers),
        "runtimeMarkerOffsets": [f"0x{offset:x}" for offset in marker_offsets],
        "runtimeMarkers": [
            {
                "offset": f"0x{item['offset']:x}",
                "value": item["value"],
            }
            for item in runtime_markers
        ],
        "codeSignatureRanges": [
            {
                "offset": f"0x{item['offset']:x}",
                "size": item["size"],
            }
            for item in signature_ranges
        ],
        "normalizedLinkeditSegments": adjusted_linkedit_segments,
        "excludedRangeCount": len(merged_ranges),
    }


def machoslice_end(macho_slice: MachOSlice) -> int:
    return macho_slice.file_offset + macho_slice.size


def inspect_macho(data: bytes) -> dict[str, Any]:
    slices, file_format = macho_slices(data)
    slice_reports = [_inspect_slice(data, macho_slice) for macho_slice in slices]

    canonical = bytearray(NORMALIZATION_DOMAIN)
    canonical.extend(struct.pack(">I", len(slice_reports)))
    for item in slice_reports:
        digest = bytes.fromhex(item["normalizedSha256"])
        canonical.extend(
            struct.pack(
                ">III",
                item["cputype"] & 0xFFFFFFFF,
                item["cpusubtype"] & 0xFFFFFFFF,
                len(digest),
            )
        )
        canonical.extend(digest)

    return {
        "format": file_format,
        "size": len(data),
        "rawSha256": sha256_bytes(data),
        "normalizedSha256": sha256_bytes(bytes(canonical)),
        "architectures": [item["architecture"] for item in slice_reports],
        "runtimeMarkerCount": sum(
            item["runtimeMarkerCount"] for item in slice_reports
        ),
        "runtimeMarkerOffsets": [
            offset
            for item in slice_reports
            for offset in item["runtimeMarkerOffsets"]
        ],
        "slices": slice_reports,
    }


def compare_machos(package: bytes, device: bytes) -> dict[str, Any]:
    package_report = inspect_macho(package)
    device_report = inspect_macho(device)
    exact = package_report["rawSha256"] == device_report["rawSha256"]
    normalized = (
        package_report["normalizedSha256"] == device_report["normalizedSha256"]
    )
    if exact:
        status = "exact"
    elif normalized:
        status = "normalized-match"
    else:
        status = "different"
    return {
        "exact": exact,
        "normalized": normalized,
        "status": status,
        "package": package_report,
        "device": device_report,
    }


def _safe_member_path(name: str) -> str:
    path = PurePosixPath(name)
    if path.is_absolute() or ".." in path.parts or not path.parts:
        raise VerifyError(f"unsafe package member path: {name}")
    return str(path)


def _ar_members(data: bytes) -> dict[str, bytes]:
    if not data.startswith(b"!<arch>\n"):
        raise VerifyError("DEB is not an ar archive")
    members: dict[str, bytes] = {}
    cursor = 8
    while cursor < len(data):
        if cursor + 60 > len(data):
            raise VerifyError("truncated ar member header")
        header = data[cursor:cursor + 60]
        if header[58:60] != b"`\n":
            raise VerifyError("invalid ar member trailer")
        name_field = header[:16].decode("ascii", errors="replace").strip()
        try:
            member_size = int(header[48:58].decode("ascii").strip())
        except ValueError as error:
            raise VerifyError("invalid ar member size") from error
        content_start = cursor + 60
        content_end = content_start + member_size
        if content_end > len(data):
            raise VerifyError(f"truncated ar member: {name_field}")
        content = data[content_start:content_end]
        name = name_field.rstrip("/")
        if name.startswith("#1/"):
            try:
                name_size = int(name[3:])
            except ValueError as error:
                raise VerifyError("invalid BSD ar filename length") from error
            name = content[:name_size].rstrip(b"\0").decode(
                "utf-8", errors="replace"
            )
            content = content[name_size:]
        members[name] = content
        cursor = content_end + (member_size & 1)
    return members


def _open_tar(name: str, data: bytes) -> tuple[tarfile.TarFile, Any]:
    stream: Any = None
    try:
        if name.endswith((".xz", ".lzma")):
            stream = lzma.LZMAFile(io.BytesIO(data))
            archive = tarfile.open(fileobj=stream, mode="r:")
        else:
            stream = io.BytesIO(data)
            archive = tarfile.open(fileobj=stream, mode="r:*")
        return archive, stream
    except (EOFError, lzma.LZMAError, tarfile.TarError) as error:
        if stream is not None:
            stream.close()
        raise VerifyError(f"cannot open {name}: {error}") from error


def read_deb(path: Path) -> tuple[dict[str, str], dict[str, bytes]]:
    members = _ar_members(path.read_bytes())
    if "debian-binary" not in members:
        raise VerifyError("DEB has no debian-binary member")
    control_member = next(
        (name for name in members if name.startswith("control.tar")), None
    )
    data_member = next(
        (name for name in members if name.startswith("data.tar")), None
    )
    if control_member is None or data_member is None:
        raise VerifyError("DEB must contain control.tar.* and data.tar.*")

    control: dict[str, str] = {}
    archive, stream = _open_tar(control_member, members[control_member])
    try:
        control_info = next(
            (
                member
                for member in archive.getmembers()
                if PurePosixPath(member.name).name == "control"
                and member.isfile()
            ),
            None,
        )
        if control_info is None:
            raise VerifyError("control archive has no control file")
        control_file = archive.extractfile(control_info)
        if control_file is None:
            raise VerifyError("control archive has no readable control file")
        control = parse_control(
            control_file.read().decode("utf-8", errors="replace")
        )
    except (EOFError, lzma.LZMAError, tarfile.TarError) as error:
        raise VerifyError(f"cannot read {control_member}: {error}") from error
    finally:
        archive.close()
        stream.close()

    components: dict[str, bytes] = {}
    archive, stream = _open_tar(data_member, members[data_member])
    try:
        for member in archive:
            if not member.isfile():
                continue
            relative = _safe_member_path(member.name)
            file = archive.extractfile(member)
            if file is None:
                continue
            content = file.read()
            if is_macho(content):
                components[relative] = content
    except (EOFError, lzma.LZMAError, tarfile.TarError) as error:
        raise VerifyError(f"cannot read {data_member}: {error}") from error
    finally:
        archive.close()
        stream.close()
    return control, components


class LocalDeviceSource:
    def __init__(self, root: Path, kind: str):
        self.root = root.resolve()
        self.kind = kind
        self._basename_index: dict[str, list[Path]] | None = None

    def describe(self) -> dict[str, Any]:
        return {
            "kind": self.kind,
            "root": str(self.root),
        }

    def _index(self) -> dict[str, list[Path]]:
        if self._basename_index is None:
            index: dict[str, list[Path]] = {}
            for directory, _, filenames in os.walk(self.root):
                for filename in filenames:
                    candidate = Path(directory) / filename
                    index.setdefault(filename, []).append(candidate)
            self._basename_index = index
        return self._basename_index

    def read_component(self, relative: str) -> tuple[bytes, str] | None:
        exact = self.root / relative
        if exact.is_file():
            return exact.read_bytes(), str(exact)

        candidates = self._index().get(PurePosixPath(relative).name, [])
        scored: list[tuple[int, Path]] = []
        for candidate in candidates:
            suffix = candidate.relative_to(self.root).as_posix()
            score = 0
            if relative == suffix:
                score = 3
            elif relative.endswith("/" + suffix):
                score = 2
            elif suffix.endswith("/" + relative):
                score = 1
            scored.append((score, candidate))
        if not scored:
            return None
        best_score = max(score for score, _ in scored)
        matches = [candidate for score, candidate in scored if score == best_score]
        if len(matches) != 1:
            raise VerifyError(
                f"ambiguous device component for {relative}: "
                + ", ".join(str(item) for item in matches)
            )
        return matches[0].read_bytes(), str(matches[0])


class HttpDeviceSource:
    def __init__(self, config: dict[str, Any], default_timeout: float):
        base_url = str(
            config.get("baseUrl")
            or config.get("rootUrl")
            or config.get("url")
            or ""
        ).strip()
        if not base_url and config.get("host"):
            scheme = str(config.get("scheme", "http"))
            host = str(config["host"])
            port = config.get("port")
            base_url = f"{scheme}://{host}" + (f":{port}" if port else "")
        if not base_url:
            raise VerifyError("HTTP config needs baseUrl, rootUrl, url, or host")
        parsed = urllib.parse.urlparse(base_url)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            raise VerifyError("HTTP config base URL must use http or https")
        self.base_url = base_url.rstrip("/")
        self.remote_root = str(config.get("remoteRoot", "")).strip("/")
        self.component_urls = config.get("componentUrls", {})
        if not isinstance(self.component_urls, dict):
            raise VerifyError("componentUrls must be a JSON object")
        headers = config.get("headers", {})
        if not isinstance(headers, dict):
            raise VerifyError("headers must be a JSON object")
        self.headers = {
            str(name): str(value) for name, value in headers.items()
        }
        self.url_template = config.get("urlTemplate")
        self.timeout = float(config.get("timeout", default_timeout))
        if self.timeout <= 0:
            raise VerifyError("HTTP timeout must be greater than zero")

    def describe(self) -> dict[str, Any]:
        return {
            "kind": "http",
            "baseUrl": self.base_url,
            "remoteRoot": "/" + self.remote_root if self.remote_root else "",
            "componentUrlCount": len(self.component_urls),
            "readOnly": True,
        }

    def _component_url(self, relative: str) -> str:
        direct = self.component_urls.get(relative)
        if direct:
            return str(direct)
        remote_path = (
            f"{self.remote_root}/{relative}" if self.remote_root else relative
        ).lstrip("/")
        quoted_path = urllib.parse.quote(remote_path, safe="/")
        if self.url_template:
            try:
                return str(self.url_template).format(
                    base=self.base_url,
                    path=quoted_path,
                    remotePath=quoted_path,
                )
            except (KeyError, ValueError) as error:
                raise VerifyError(f"invalid HTTP urlTemplate: {error}") from error
        return f"{self.base_url}/{quoted_path}"

    def read_component(self, relative: str) -> tuple[bytes, str] | None:
        url = self._component_url(relative)
        request = urllib.request.Request(url, headers=self.headers, method="GET")
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                data = response.read()
                final_url = response.geturl()
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise VerifyError(f"HTTP {error.code} while reading {url}") from error
        except (OSError, urllib.error.URLError) as error:
            raise VerifyError(f"HTTP read failed for {url}: {error}") from error
        if not is_macho(data):
            raise VerifyError(f"HTTP response is not Mach-O: {url}")
        return data, final_url


def build_report(
    package_path: Path,
    control: dict[str, str],
    package_components: dict[str, bytes],
    device_source: LocalDeviceSource | HttpDeviceSource,
) -> dict[str, Any]:
    components: list[dict[str, Any]] = []
    for relative in sorted(package_components):
        package_data = package_components[relative]
        package_info = inspect_macho(package_data)
        device_result = device_source.read_component(relative)
        if device_result is None:
            components.append(
                {
                    "path": relative,
                    "package": package_info,
                    "device": None,
                    "comparison": {
                        "exact": False,
                        "normalized": False,
                        "status": "missing",
                    },
                }
            )
            continue
        device_data, device_location = device_result
        comparison = compare_machos(package_data, device_data)
        components.append(
            {
                "path": relative,
                "package": package_info,
                "device": {
                    **comparison["device"],
                    "source": device_location,
                },
                "comparison": {
                    key: comparison[key]
                    for key in ("exact", "normalized", "status")
                },
            }
        )

    exact_count = sum(
        1 for item in components if item["comparison"]["exact"]
    )
    normalized_count = sum(
        1 for item in components if item["comparison"]["normalized"]
    )
    missing_count = sum(
        1 for item in components if item["comparison"]["status"] == "missing"
    )
    different_count = len(components) - normalized_count - missing_count
    all_normalized_match = bool(components) and normalized_count == len(components)
    return {
        "schema": SCHEMA,
        "generatedAt": utc_timestamp(),
        "readOnly": True,
        "package": {
            "path": str(package_path),
            "sha256": sha256_file(package_path),
            "version": control.get("Version"),
            "architecture": control.get("Architecture"),
            "modifiedAt": utc_timestamp(package_path.stat().st_mtime),
            "componentCount": len(components),
        },
        "device": device_source.describe(),
        "components": components,
        "summary": {
            "components": len(components),
            "exact": exact_count,
            "normalizedMatch": normalized_count,
            "normalizedOnly": normalized_count - exact_count,
            "different": different_count,
            "missing": missing_count,
        },
        "allNormalizedMatch": all_normalized_match,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument("--deb", type=Path, required=True, help="input DEB")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument(
        "--device-dir",
        type=Path,
        help="mounted device component directory",
    )
    source.add_argument(
        "--jbroot",
        type=Path,
        help="mounted device jbroot",
    )
    source.add_argument(
        "--http-config",
        type=Path,
        help="read-only JSON configuration for device HTTP GET",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=10.0,
        help="HTTP timeout in seconds (default: 10)",
    )
    parser.add_argument(
        "--out",
        type=Path,
        help="optionally write the JSON report to this path",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        package_path = args.deb.resolve()
        if not package_path.is_file():
            raise VerifyError(f"DEB not found: {package_path}")
        control, package_components = read_deb(package_path)
        if not package_components:
            raise VerifyError("DEB contains no Mach-O components")

        if args.device_dir is not None:
            if not args.device_dir.is_dir():
                raise VerifyError(f"device directory not found: {args.device_dir}")
            device_source: LocalDeviceSource | HttpDeviceSource = LocalDeviceSource(
                args.device_dir, "device-directory"
            )
        elif args.jbroot is not None:
            if not args.jbroot.is_dir():
                raise VerifyError(f"jbroot not found: {args.jbroot}")
            device_source = LocalDeviceSource(args.jbroot, "jbroot")
        else:
            config_path = args.http_config.resolve()
            try:
                config = json.loads(config_path.read_text(encoding="utf-8"))
            except FileNotFoundError:
                raise VerifyError(f"HTTP config not found: {config_path}") from None
            except json.JSONDecodeError as error:
                raise VerifyError(f"invalid HTTP config JSON: {error}") from error
            if not isinstance(config, dict):
                raise VerifyError("HTTP config root must be a JSON object")
            device_source = HttpDeviceSource(config, args.timeout)

        report = build_report(
            package_path,
            control,
            package_components,
            device_source,
        )
    except (OSError, VerifyError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    encoded = json.dumps(report, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(encoded, encoding="utf-8")
    print(encoded, end="")
    return 0 if report["allNormalizedMatch"] else 1


if __name__ == "__main__":
    raise SystemExit(main())

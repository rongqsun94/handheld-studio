#!/usr/bin/env python3
"""Wrap the pinned Minesweeper homebrew's unencrypted content in a test cartridge."""

import hashlib
from pathlib import Path
import struct
import sys


EXPECTED_HASH = "0ca6f49b8b075e36a2ebef1535b3c70704c2660fa8c844fd1d2a03e10e9c392b"
SECTOR_SIZE = 0x200


def align(value: int, boundary: int) -> int:
    return (value + boundary - 1) // boundary * boundary


def create_fixture(input_path: Path, output_directory: Path) -> None:
    cia = input_path.read_bytes()
    if hashlib.sha256(cia).hexdigest() != EXPECTED_HASH:
        raise ValueError("Expected the pinned Cam-2002/Minesweeper-3DS release 11 fixture")

    header, _, _, certificates, ticket, metadata, _, content_size = struct.unpack_from("<IHHIIIIQ", cia)
    offset = align(header, 64)
    for length in (certificates, ticket, metadata):
        offset = align(offset + length, 64)
    content = cia[offset:offset + content_size]
    if content[0x100:0x104] != b"NCCH" or not content[0x18F] & 4:
        raise ValueError("The pinned fixture must contain a plaintext NCCH image")
    expected_size = struct.unpack_from("<I", content, 0x104)[0] * SECTOR_SIZE
    if expected_size != len(content) or content_size % SECTOR_SIZE:
        raise ValueError("The fixture's single NCCH image has unexpected dimensions")

    cartridge = bytearray(0x4000)
    cartridge[0x100:0x104] = b"NCSD"
    struct.pack_into("<I", cartridge, 0x104, (len(cartridge) + len(content)) // SECTOR_SIZE)
    cartridge[0x108:0x110] = content[0x108:0x110]
    struct.pack_into("<II", cartridge, 0x120, len(cartridge) // SECTOR_SIZE, len(content) // SECTOR_SIZE)
    cartridge[0x190:0x198] = content[0x108:0x110]
    cartridge.extend(content)

    for suffix in (".cci", ".3ds"):
        (output_directory / f"minesweeper{suffix}").write_bytes(cartridge)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(f"usage: {sys.argv[0]} MINESWEEPER_CIA OUTPUT_DIRECTORY")
    create_fixture(Path(sys.argv[1]), Path(sys.argv[2]))

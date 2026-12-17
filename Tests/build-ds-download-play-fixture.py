#!/usr/bin/env python3
# SPDX-License-Identifier: CC0-1.0
"""Build original reset-path fixtures. These are not usable DS firmware dumps."""

import argparse
from pathlib import Path
import runpy
import struct
import tempfile
import zlib


TESTS = Path(__file__).resolve().parent
CARTRIDGE = runpy.run_path(str(TESTS / "ds-cartridge-behavior.py"))
RESULT = 0x023F0060
SETTINGS_RESULT = 0x023F0080
FLASH_ADDRESS = 0x065432
RESET_MARKER = 0x52535431
DIRECT_MARKER = 0x44495231
COMPLETED = 0x444F4E45
SEED_BYTE = 0x47
RESULT_BYTE = 0x5E
FLASH_SIZE = 512 * 1024


def with_classified_crc(image, expected_crc):
    """Pad original BIOS bytes using melonDS's CRC32-based boot-path classifier."""
    # Add a four-byte correction word after the original program. It is never executed.
    zero_crc = zlib.crc32(image + bytes(4))
    pivots = {}
    for bit in range(32):
        patch = 1 << bit
        effect = zero_crc ^ zlib.crc32(image + patch.to_bytes(4, "little"))
        while effect:
            pivot = effect.bit_length() - 1
            if pivot not in pivots:
                pivots[pivot] = effect, patch
                break
            previous, coefficient = pivots[pivot]
            effect ^= previous
            patch ^= coefficient
    target = expected_crc ^ zero_crc
    correction = 0
    while target:
        effect, coefficient = pivots[target.bit_length() - 1]
        target ^= effect
        correction ^= coefficient
    output = image + correction.to_bytes(4, "little")
    assert zlib.crc32(output) == expected_crc
    return output


def firmware_settings():
    # This contains only the original test settings header. The fixture BIOS starts directly
    # at the diagnostic and does not load any firmware menu program from this file.
    firmware = bytearray(0x40000)
    firmware[8:12] = b"MAC0"
    firmware[0x1D:0x20] = b"\x20\xff\xff"
    struct.pack_into("<H", firmware, 0x20, 0x3FE00 >> 3)
    struct.pack_into("<H", firmware, 0x2C, 0x138)
    firmware[0x36:0x3C] = bytes.fromhex("024848445300")
    struct.pack_into("<H", firmware, 0x3C, 0x3FFE)
    for offset, settings in ((0x3FE00, 0x41), (0x3FF00, 0x42)):
        struct.pack_into("<H", firmware, offset + 0x64, settings)  # Autostart set, different language bits
        struct.pack_into("<H", firmware, offset + 0x72, CARTRIDGE["crc16"](firmware[offset:offset + 0x70]))
    return firmware


def build(output):
    # Numeric classifier values are from melonDS 1.1 src/MemConstants.h. The production
    # core is unchanged. All bytes before the correction word are original code or padding.
    bios7_size, bios7_crc = 0x4000, 0x1280F0D5
    bios9_size, bios9_crc = 0x1000, 0x2AB23573
    system = output / "system"
    system.mkdir(parents=True, exist_ok=True)
    source_bytes = (TESTS / "ds-download-play-reset-guest.c").read_bytes()
    with tempfile.TemporaryDirectory(prefix="handheld-ds-download-play-") as directory:
        source = Path(directory) / "reset-probe.c"
        source.write_bytes(source_bytes)
        code = {}
        for native, infrared in ((0, 0), (0, 1), (1, 0)):
            code[native, infrared] = bytes(CARTRIDGE["compile_arm9_guest"](
                source, NativeReset=native, InfraredCart=infrared, ResultAddress=RESULT, FlashAddress=FLASH_ADDRESS,
                ResetMarker=RESET_MARKER, DirectMarker=DIRECT_MARKER, Completed=COMPLETED,
                SeedByte=SEED_BYTE, ResultByte=RESULT_BYTE))
        source.write_bytes((TESTS / "ds-download-play-settings-guest.c").read_bytes())
        bios7 = bytes(CARTRIDGE["compile_arm9_guest"](source, SettingsResult=SETTINGS_RESULT, Completed=COMPLETED))
    assert len(bios7) <= bios7_size - 4 and len(code[1, 0]) <= bios9_size - 4
    (system / "bios7.bin").write_bytes(with_classified_crc(bios7.ljust(bios7_size - 4, b"\0"), bios7_crc))
    (system / "bios9.bin").write_bytes(with_classified_crc(code[1, 0].ljust(bios9_size - 4, b"\0"), bios9_crc))
    (system / "firmware.bin").write_bytes(firmware_settings())
    CARTRIDGE["nds_diagnostic"](output / "slot1-probe.nds", "ADAJ", code[0, 0], title=b"RESET PROBE")
    CARTRIDGE["nds_diagnostic"](output / "host-probe.nds", "IRBJ", code[0, 1], title=b"HOST PROBE")
    seed = bytearray(b"\xff" * FLASH_SIZE)
    seed[FLASH_ADDRESS] = SEED_BYTE
    (output / "slot1-probe.sav").write_bytes(seed)
    (output / "host-probe.sav").write_bytes(seed)
    return system


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    print(build(args.output.resolve()))

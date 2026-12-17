#!/usr/bin/env python3
"""Verify all MBC30 ROM and SRAM banks with ZoomTen's public Game Boy Color diagnostic."""

import argparse
import ctypes as C
import hashlib
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import struct
import subprocess
import tempfile
import zlib


ROOT = Path(__file__).resolve().parents[1]
ROM_NAME = "MBC3_Test.gbc"
ROM_URL = "https://github.com/ZoomTen/mbc30test/releases/download/v1.1/MBC3_Test.gbc"
ROM_SHA256 = "e93656e7836cf72d43bc34ead33d99bc1fdfe41b57f8f066d9f94a684f83b326"
BANK_SIZE = 8192
BANK_COUNT = 8
SAVE_SIZE = BANK_SIZE * BANK_COUNT
# The four WRAM bytes, from the author's v1.1 ram.asm, contain the pass count,
# failure count, last bank tested and whether the last bank failed. 256 passes wrap to zero.
ROM_VERDICT = bytes([0, 0, 255, 0])
SRAM_VERDICT = bytes([8, 0, 7, 0])
MAX_FRAMES = 950


def author_rom():
    assets = ROOT / ".build" / "mbc30-public-qa"
    assets.mkdir(parents=True, exist_ok=True)
    fetcher = runpy.run_path(ROOT / "Scripts" / "fetch-fixtures.py")
    fixture = fetcher["Fixture"](ROM_NAME, ROM_URL, ROM_SHA256)
    fetcher["fetch"](fixture, assets)
    rom = assets / ROM_NAME
    data = rom.read_bytes()
    assert len(data) == 4 * 1024 * 1024 and data[0x147:0x14a] == bytes([0x13, 0x07, 0x05])
    print(f"ZoomTen v1.1 fixture: {len(data)} bytes, SHA-256 {ROM_SHA256}")
    return rom


def seeded_battery(player=0):
    battery = bytearray([0xff]) * SAVE_SIZE
    for bank in range(BANK_COUNT):
        battery[bank * BANK_SIZE + 0x25] = 0x60 + bank * 5 + player
    return bytes(battery)


def written_battery(seed):
    battery = bytearray(seed)
    for bank in range(BANK_COUNT):
        battery[bank * BANK_SIZE] = bank
    return bytes(battery)


def wait_for_verdict(bridge, session, verdict):
    for _ in range(MAX_FRAMES):
        bridge.frames(session, 1)
        if bridge.read(session, 2)[:4] == verdict:
            # Present the next video frame after the guest writes its status text.
            bridge.frames(session, 2)
            return
    raise AssertionError(f"Never observed MBC30 guest verdict {tuple(verdict)}")


def write_frame(bridge, session, path):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    frame = bridge.frame(session)
    width, height = frame.width, frame.height
    bgra = bridge.pixels(session, 0, 0, width, height)
    rgb = bytearray(width * height * 3)
    rgb[0::3] = bgra[2::4]
    rgb[1::3] = bgra[1::4]
    rgb[2::3] = bgra[0::4]
    stride = width * 3
    scanlines = b"".join(b"\0" + rgb[offset:offset + stride] for offset in range(0, len(rgb), stride))
    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header)
                     + chunk(b"IDAT", zlib.compress(scanlines)) + chunk(b"IEND", b""))


def verify_standalone(bridge, core, rom, work, label):
    seed = seeded_battery()
    expected = written_battery(seed)
    save = work / f"{label}.sav"
    with bridge.boot(core, rom) as session:
        assert bridge.memory_size(session, 0) == SAVE_SIZE
        bridge.write(session, 0, seed)
        wait_for_verdict(bridge, session, ROM_VERDICT)
        if label == "mGBA":
            write_frame(bridge, session, work / "Handheld-MBC30-ROM.png")
        wait_for_verdict(bridge, session, SRAM_VERDICT)
        if label == "mGBA":
            write_frame(bridge, session, work / "Handheld-MBC30-SRAM.png")
        saved = bridge.read(session, 0)
        assert saved == expected, f"{label} SRAM differed outside the expected bank writes"
        save.write_bytes(saved)

    with bridge.boot(core, rom) as session:
        assert bridge.memory_size(session, 0) == SAVE_SIZE
        bridge.write(session, 0, save.read_bytes())
        assert bridge.read(session, 0) == expected
        wait_for_verdict(bridge, session, ROM_VERDICT)
        wait_for_verdict(bridge, session, SRAM_VERDICT)
        assert bridge.read(session, 0) == expected
    print(f"PASS {label}: 256 ROM banks, eight SRAM banks, exact {SAVE_SIZE}-byte save and cold import")


def verify_link(bridge, core, rom, work):
    create = bridge.bind("create_with_gb_link", [C.c_char_p] * 5 + [C.c_void_p, C.c_size_t], C.c_void_p)
    error = C.create_string_buffer(1024)
    args = [os.fsencode(path) for path in (core, rom, rom, work, work)]
    session = create(*args, error, len(error))
    assert session, error.value.decode(errors="replace")
    try:
        channels = (0, 3)
        seeds = [seeded_battery(player) for player in (1, 2)]
        expected = [written_battery(seed) for seed in seeds]
        for channel, seed in zip(channels, seeds):
            assert bridge.memory_size(session, channel) == SAVE_SIZE
            bridge.write(session, channel, seed)

        for _ in range(MAX_FRAMES):
            bridge.frames(session, 1)
            if all(bridge.read(session, channel)[7 * BANK_SIZE] == 7 for channel in channels):
                break
        bridge.frames(session, 50)
        assert [bridge.read(session, channel) for channel in channels] == expected
        write_frame(bridge, session, work / "Handheld-MBC30-SameBoy-Link.png")
        print("PASS SameBoy link: both players wrote and retained eight independent 8 KiB SRAM banks")
    finally:
        bridge.destroy(session)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=ROOT / "dist" / "Handheld Studio.app")
    parser.add_argument("--evidence", type=Path, help="write the three verified frame captures to this directory")
    options = parser.parse_args()
    app = options.app.resolve()
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    contents = app / "Contents"
    version = plistlib.loads((contents / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    cores = contents / "Resources" / "Cores" / os.uname().machine
    mgba = cores / "mgba_cheats_libretro.dylib"
    sameboy = cores / "sameboy_libretro.dylib"
    print(f"Signed Handheld Studio {version} ({os.uname().machine})")
    for core in (mgba, sameboy):
        print(f"{core.name} SHA-256 {hashlib.sha256(core.read_bytes()).hexdigest()}")
    rom = author_rom()
    bridge_type = runpy.run_path(ROOT / "Tests" / "fixture-behavior.py")["Bridge"]

    with tempfile.TemporaryDirectory(prefix="handheld-mbc30-") as directory:
        work = Path(directory)
        library = work / "RetroBridge.dylib"
        source = ROOT / "Sources" / "RetroBridge"
        subprocess.run(["xcrun", "clang", "-dynamiclib", "-O2", "-I", source / "include",
                        source / "RetroBridge.c", "-o", library], check=True)
        bridge = bridge_type(library, work)
        verify_standalone(bridge, mgba, rom, work, "mGBA")
        verify_standalone(bridge, sameboy, rom, work, "SameBoy")
        verify_link(bridge, sameboy, rom, work)
        if options.evidence:
            options.evidence.mkdir(parents=True, exist_ok=True)
            for capture in sorted(work.glob("Handheld-MBC30-*.png")):
                shutil.copy2(capture, options.evidence / capture.name)


if __name__ == "__main__":
    main()

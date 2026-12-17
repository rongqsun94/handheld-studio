#!/usr/bin/env python3
"""Test original e-Reader dotcode swipes and a GBA cable using the native bridge."""

import argparse
import ctypes as C
import os
from pathlib import Path
import re
import runpy
import struct
import subprocess
import tempfile
from contextlib import contextmanager


LINK = runpy.run_path(str(Path(__file__).with_name("gba-link-behavior.py")))
ROOT = LINK["ROOT"]
GUEST = Path(__file__).with_name("gba-ereader-guest.c")
SIZES = (1872, 2912)
CARDS = tuple(bytes((seed + step * index) & 255 for index in range(size))
              for seed, step, size in zip((0x41, 0x92), (29, -11), SIZES))
FLASH_MARK = 0x1234
PEER_MARK = 0x2345


def make_rom(work, output, reader):
    source = work / ("scanner.o" if reader else "receiver.o")
    subprocess.run(["xcrun", "clang", "-target", "arm-none-eabi", "-mcpu=arm7tdmi", "-marm",
                    "-Os", "-Wall", "-Wextra", "-Werror", "-ffreestanding", "-fno-builtin",
                    "-fno-jump-tables", "-fno-stack-protector", f"-DIS_READER={int(reader)}",
                    "-c", GUEST, "-o", source], check=True)
    relocations = subprocess.check_output(["xcrun", "llvm-objdump", "-r", "-j", ".text", source], text=True)
    assert "R_ARM_" not in relocations, relocations
    dump = subprocess.check_output(["xcrun", "llvm-objdump", "-s", "-j", ".text", source], text=True)
    data = bytearray()
    for line in dump.splitlines():
        words = line.split()
        if words and re.fullmatch(r"[0-9a-f]{4,8}", words[0]):
            for word in words[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", word):
                    break
                data.extend(bytes.fromhex(word))
    assert 64 <= len(data) < 0x7000, len(data)
    rom = bytearray(0x8000)
    struct.pack_into("<I", rom, 0, 0xEA00007E)
    rom[0xA0:0xAC] = b"OPTICAL TEST" if reader else b"CABLE RECV  "
    rom[0xAC:0xB2] = b"PSAJ00" if reader else b"AXVJ00"
    rom[0xB2] = 0x96
    rom[0xBD] = (-0x19 - sum(rom[0xA0:0xBD])) & 255
    rom[0x200:0x200 + len(data)] = data
    rom[0x7800:0x780C] = b"FLASH1M_V103"
    output.write_bytes(rom)


def build_fixtures(work, output):
    output.mkdir(parents=True, exist_ok=True)
    reader, receiver = (output / name for name in ("GBA-eReader-Scanner.gba", "GBA-eReader-Receiver.gba"))
    make_rom(work, reader, True)
    make_rom(work, receiver, False)
    for letter, card in zip("AB", CARDS):
        (output / f"Original-Dotcode-{letter}.raw").write_bytes(card)
    return reader, receiver


def make_bridge(work):
    bridge = LINK["make_bridge"](work)
    pointer = C.c_void_p
    for name, args, result in (
        ("create", [C.c_char_p] * 4 + [pointer, C.c_size_t], pointer),
        ("ereader_pending", [pointer, C.c_uint], C.c_int),
        ("ereader_queue", [pointer, C.c_uint, pointer, C.c_size_t, C.POINTER(C.c_size_t), C.c_size_t], C.c_bool),
    ):
        function = getattr(bridge, f"rb_{name}")
        function.argtypes, function.restype = args, result
    return bridge


def queue(bridge, session, seat, *cards):
    data = b"".join(cards)
    sizes = (C.c_size_t * len(cards))(*(len(card) for card in cards))
    return bridge.rb_ereader_queue(session, seat, data, len(data), sizes, len(cards))


def canonical_bitmap(path):
    # The optional original raw2bmp reference uses bottom-up 1-bit pixels and a black/white palette.
    data = path.read_bytes()
    assert data[:2] == b"BM" and len(data) >= 62, path
    offset = struct.unpack_from("<I", data, 10)[0]
    header, width, height, planes, bits, compression = struct.unpack_from("<IiiHHI", data, 14)
    assert (header, width, height, planes, bits, compression) == (40, 639, 44, 1, 1, 0), path
    assert offset >= 62 and len(data) == offset + 80 * height, path
    assert data[54:62] == b"\x00\x00\x00\x00\xff\xff\xff\x00", path
    return bytes(value ^ 255 for row in reversed(range(height))
                 for value in data[offset + 80 * row:offset + 80 * (row + 1)])


@contextmanager
def start(bridge, core, paths, work):
    work.mkdir()
    error = C.create_string_buffer(1024)
    create = bridge.rb_create if len(paths) == 1 else bridge.rb_create_with_gba_link
    session = create(*(os.fsencode(path) for path in (core, *paths, work, work)), error, len(error))
    assert session, error.value.decode(errors="replace")
    try:
        yield session
    finally:
        bridge.rb_destroy(session)


def run(bridge, session, count):
    for _ in range(count):
        assert bridge.rb_run(session)


def screen(bridge, session, seat, card, linked):
    frame = bridge.rb_frame(session)
    assert frame.pixels and frame.height == 160 and frame.width >= 240 * (seat + 1)
    offset = 240 * seat

    def pixel(x, y):
        return C.string_at(frame.pixels + y * frame.stride + (offset + x) * 4, 3)

    red, green, blue = pixel(44, 75)
    if card:
        assert green > red * 2 and green > blue * 2, (seat, card, red, green, blue)
        marker = pixel(158, 88)
        assert (min(marker) > 230) == (card == 2), (seat, card, marker)
    linked_color = pixel(110, 146)
    assert (linked_color[1] > 150) == linked, (seat, linked_color)


def screenshot(bridge, session, path):
    frame = bridge.rb_frame(session)
    pixels = bytearray()
    for y in range(frame.height):
        row = C.string_at(frame.pixels + y * frame.stride, frame.width * 4)
        for x in range(frame.width):
            pixels.extend(row[x * 4:x * 4 + 3])
    path.write_bytes(f"P6\n{frame.width} {frame.height}\n255\n".encode() + pixels)


def swipe(bridge, session, seat):
    if seat == 1:
        bridge.rb_set_second_input(session, 1 << 8)
    else:
        bridge.rb_set_input(session, 1 << 8, 0, 0, False)
    run(bridge, session, 30)
    if seat == 1:
        bridge.rb_set_second_input(session, 0)
    else:
        bridge.rb_set_input(session, 0, 0, 0, False)
    run(bridge, session, 5)


def saved(bridge, session, seat, offset, expected):
    memory = 0 if seat == 0 else 3
    size = bridge.rb_memory_size(session, memory)
    assert size > offset + len(expected), size
    battery = C.create_string_buffer(size)
    assert bridge.rb_read_memory(session, memory, battery, size)
    assert battery.raw[offset:offset + len(expected)] == expected, (seat, battery.raw[offset:offset + len(expected)])


def verify(bridge, single, link, roms, work, frames, bitmap=None):
    pending = bridge.rb_ereader_pending
    with start(bridge, single, roms[:1], work / "single") as session:
        run(bridge, session, 12)
        assert pending(session, 0) == 0 and pending(session, 1) == -1
        assert not queue(bridge, session, 1, CARDS[0])
        assert not queue(bridge, session, 0, CARDS[0], bytes(701))
        assert not queue(bridge, session, 0)
        assert pending(session, 0) == 0
        swipe(bridge, session, 0)
        saved(bridge, session, 0, FLASH_MARK + 1, b"\xff\xff")
        assert queue(bridge, session, 0, bytes(SIZES[0]))
        swipe(bridge, session, 0)
        assert pending(session, 0) == 0
        saved(bridge, session, 0, FLASH_MARK + 1, b"\xff\xff")
        if bitmap:
            assert queue(bridge, session, 0, bitmap)
            swipe(bridge, session, 0)
            assert pending(session, 0) == 0
            screen(bridge, session, 0, 1, False)
            saved(bridge, session, 0, FLASH_MARK + 1, b"\x41\xff")
            print("PASS classic bitmap quiet margin and optical scan reached the original cartridge payload")
        assert queue(bridge, session, 0, *CARDS)
        assert pending(session, 0) == 2
        swipe(bridge, session, 0)
        assert pending(session, 0) == 1
        screen(bridge, session, 0, 1, False)
        assert queue(bridge, session, 0, CARDS[0])
        swipe(bridge, session, 0)
        assert pending(session, 0) == 1
        screen(bridge, session, 0, 2, False)
        swipe(bridge, session, 0)
        assert pending(session, 0) == 0
        screen(bridge, session, 0, 1, False)
        saved(bridge, session, 0, FLASH_MARK + 1, b"\x41\x92")
        assert queue(bridge, session, 0, *((CARDS[0],) * 15))
        assert not queue(bridge, session, 0, *CARDS)
        assert pending(session, 0) == 15
        assert queue(bridge, session, 0, CARDS[1])
        assert not queue(bridge, session, 0, CARDS[1])
        assert pending(session, 0) == 16
    print("PASS solo scanner rejected invalid and overflow swipes atomically, observed both dotcodes in FIFO order")

    for seat in (0, 1):
        paths = roms if seat == 0 else tuple(reversed(roms))
        with start(bridge, link, paths, work / f"link-{seat + 1}") as session:
            run(bridge, session, 18)
            assert pending(session, seat) == 0 and pending(session, 1 - seat) == -1
            assert not queue(bridge, session, 1 - seat, CARDS[0])
            assert queue(bridge, session, seat, *CARDS)
            for card in (1, 2):
                swipe(bridge, session, seat)
                run(bridge, session, 45)
                assert pending(session, seat) == 2 - card
                screen(bridge, session, seat, card, True)
                screen(bridge, session, 1 - seat, card, True)
            saved(bridge, session, seat, FLASH_MARK + 1, b"\x41\x92")
            saved(bridge, session, 1 - seat, PEER_MARK + 1, b"\x41\x92")
            if frames:
                screenshot(bridge, session, frames / f"eReader-Cable-Seat{seat + 1}.ppm")
    print("PASS real e-Reader optical MMIO decoded both original strips and sent their words over the cable from either seat")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cores = ROOT / "Cores" / os.uname().machine
    parser.add_argument("--core", type=Path, default=cores / "mgba_ereader_libretro.dylib")
    parser.add_argument("--link-core", type=Path, default=cores / "mgba_splitscreen_libretro.dylib")
    parser.add_argument("--emit", type=Path, help="generate the original ROMs and raw strips without running")
    parser.add_argument("--screenshots", type=Path, help="write verified dual-screen frames as PPM")
    parser.add_argument("--bitmap-test", type=Path, help="also scan Original-Dotcode-A.raw converted by classic raw2bmp")
    arguments = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="hhs-ereader-") as directory:
        work = Path(directory)
        roms = build_fixtures(work, arguments.emit or work / "fixtures")
        if not arguments.emit:
            if arguments.screenshots:
                arguments.screenshots.mkdir(parents=True, exist_ok=True)
            bitmap = canonical_bitmap(arguments.bitmap_test) if arguments.bitmap_test else None
            verify(make_bridge(work), arguments.core.resolve(), arguments.link_core.resolve(), roms, work,
                   arguments.screenshots, bitmap)


if __name__ == "__main__":
    main()

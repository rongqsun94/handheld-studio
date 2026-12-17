#!/usr/bin/env python3
"""Generate and print an original test card through the application's native bridge."""

import argparse
import ctypes as C
from pathlib import Path
import runpy
import subprocess
import tempfile


LINK_TEST = runpy.run_path(str(Path(__file__).with_name("gb-link-behavior.py")))
RGBDS = LINK_TEST["RGBDS"]
CORES = LINK_TEST["CORES"]
GUEST = Path(__file__).with_name("gb-printer-guest.asm")
WIDTH = 160
HEIGHT = 80
GRAYS = (255, 170, 85, 0)
LETTERS = {
    "G": ("01111", "10000", "10000", "10111", "10001", "10001", "01110"),
    "B": ("11110", "10001", "10001", "11110", "10001", "10001", "11110"),
    "P": ("11110", "10001", "10001", "11110", "10000", "10000", "10000"),
    "R": ("11110", "10001", "10001", "11110", "10100", "10010", "10001"),
    "I": ("11111", "00100", "00100", "00100", "00100", "00100", "11111"),
    "N": ("10001", "11001", "10101", "10011", "10001", "10001", "10001"),
    "T": ("11111", "00100", "00100", "00100", "00100", "00100", "00100"),
}


def make_picture():
    pixels = [bytearray(WIDTH) for _ in range(HEIGHT)]

    def rectangle(x, y, width, height, shade):
        for row in pixels[y:y + height]:
            row[x:x + width] = bytes([shade]) * width

    rectangle(4, 4, 152, 72, 3)
    rectangle(6, 6, 148, 68, 0)
    rectangle(9, 9, 142, 3, 1)
    rectangle(9, 68, 142, 3, 2)
    for index, letter in enumerate("GB PRINT"):
        for row, pattern in enumerate(LETTERS.get(letter, ())):
            for column, pixel in enumerate(pattern):
                if pixel == "1":
                    rectangle(10 + index * 18 + column * 3, 19 + row * 3, 3, 3, 3)
    for shade in range(4):
        rectangle(11 + shade * 35, 48, 32, 14, 3)
        rectangle(12 + shade * 35, 49, 30, 12, shade)
    return pixels


def encode_tiles(pixels):
    tiles = bytearray()
    for tile_y in range(0, HEIGHT, 8):
        for tile_x in range(0, WIDTH, 8):
            for row in pixels[tile_y:tile_y + 8]:
                low = high = 0
                for pixel in row[tile_x:tile_x + 8]:
                    low = (low << 1) | (pixel & 1)
                    high = (high << 1) | (pixel >> 1)
                tiles.extend((low, high))
    return bytes(tiles)


def packet(command, payload=b""):
    body = bytes([command, 0]) + len(payload).to_bytes(2, "little") + payload
    checksum = (sum(body) & 0xffff).to_bytes(2, "little")
    return b"\x88\x33" + body + checksum + b"\x00\x00"


def build_roms(work, output, pixels):
    tiles = encode_tiles(pixels)
    (work / "gb-printer-tiles.bin").write_bytes(tiles)
    stream = bytearray(packet(1))
    for offset in range(0, len(tiles), 0x280):
        stream.extend(packet(4, tiles[offset:offset + 0x280]))
    stream.extend(packet(4))  # End of image payload.
    stream.extend(packet(2, bytes((1, 0x12, 0xe4, 0x40))))
    stream.extend(packet(0x0f))
    (work / "gb-printer-stream.bin").write_bytes(stream)
    obj = work / "printer.o"
    subprocess.run([RGBDS / "rgbasm", "-I", f"{work}/", "-o", obj, GUEST], check=True)
    output.mkdir(parents=True, exist_ok=True)
    roms = []
    for extension in ("gb", "gbc"):
        rom = output / f"Printer-Card.{extension}"
        subprocess.run([RGBDS / "rgblink", "-o", rom, obj], check=True)
        args = [RGBDS / "rgbfix", "-v", "-p", "0", "-t", "PRINTER CARD", "-m", "0x03", "-r", "2"]
        if extension == "gbc":
            args.append("-C")
        subprocess.run([*args, rom], check=True)
        roms.append(rom)
    return roms


class PrintStrip(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("top_margin", C.c_uint), ("bottom_margin", C.c_uint)]


def make_bridge(work):
    bridge = LINK_TEST["make_bridge"](work)
    ptr = C.c_void_p
    for name, args, result in (
        ("rb_game_boy_printer_supported", [ptr], C.c_bool),
        ("rb_set_game_boy_printer", [ptr, C.c_bool], C.c_bool),
        ("rb_game_boy_printer_strip", [ptr], PrintStrip),
        ("rb_consume_game_boy_printer_strip", [ptr], None),
        ("rb_reset", [ptr], None),
    ):
        function = getattr(bridge, name)
        function.argtypes = args
        function.restype = result
    return bridge


def awaited(bridge, session, description, check, frames=720):
    for _ in range(frames):
        value = check()
        if value:
            return value
        assert bridge.rb_run(session), description
    raise AssertionError(f"Timed out while {description}")


def guest_state(bridge, session):
    return bytes(LINK_TEST["read_memory"](bridge, session, 0)[:2])


def press_a(bridge, session):
    bridge.rb_set_input(session, LINK_TEST["JOYPAD_A"], 0, 0, False)
    for _ in range(2):
        assert bridge.rb_run(session)
    bridge.rb_set_input(session, 0, 0, 0, False)


def verify_strip(bridge, session, expected):
    def pending():
        strip = bridge.rb_game_boy_printer_strip(session)
        return strip if strip.pixels else None

    strip = awaited(bridge, session, "printing an original sample", pending)
    assert (strip.width, strip.height, strip.top_margin, strip.bottom_margin) == (WIDTH, HEIGHT, 16, 32)
    assert C.string_at(strip.pixels, WIDTH * HEIGHT) == expected, "Unexpected pixel layout or grayscale palette"
    assert pending().pixels == strip.pixels, "Peeking must leave the first print intact"
    bridge.rb_consume_game_boy_printer_strip(session)
    assert pending() is None


def verify(bridge, core, rom, work, expected):
    error = C.create_string_buffer(1024)
    session = LINK_TEST["start"](bridge.rb_create, core, [rom], work, error)
    assert session, error.value.decode()
    try:
        assert bridge.rb_game_boy_printer_supported(session)
        awaited(bridge, session, "booting the guest", lambda: guest_state(bridge, session) == b"\x50\0")

        # Run a full transfer with the accessory unplugged, then retry with it attached.
        press_a(bridge, session)
        awaited(bridge, session, "sending with the printer detached", lambda: guest_state(bridge, session)[1] == 1)
        assert not bridge.rb_game_boy_printer_strip(session).pixels

        assert bridge.rb_set_game_boy_printer(session, True)
        press_a(bridge, session)
        verify_strip(bridge, session, expected)
        awaited(bridge, session, "finishing serial traffic", lambda: guest_state(bridge, session)[1] == 2)

        # Reattach during a fresh session state. A new copy should match the original exactly.
        assert bridge.rb_set_game_boy_printer(session, False)
        bridge.rb_reset(session)
        awaited(bridge, session, "resetting the guest", lambda: guest_state(bridge, session) == b"\x50\0")
        assert not bridge.rb_game_boy_printer_strip(session).pixels
        assert bridge.rb_set_game_boy_printer(session, True)
        press_a(bridge, session)
        verify_strip(bridge, session, expected)
    finally:
        bridge.rb_destroy(session)
    print(f"{rom.name}: 160×80 grayscale pixels match, margins 16/32, detached and repeat behavior passed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=CORES / "sameboy_libretro.dylib")
    parser.add_argument("--emit-dir", type=Path, help="directory for the original GB/GBC guest files")
    parser.add_argument("--emit-only", action="store_true", help="build the two guests without running the native test")
    args = parser.parse_args()
    if args.emit_only and not args.emit_dir:
        parser.error("--emit-only requires --emit-dir")
    with tempfile.TemporaryDirectory(prefix="handheld-gb-printer-") as directory:
        work = Path(directory)
        picture = make_picture()
        roms = build_roms(work, args.emit_dir or work, picture)
        if args.emit_only:
            print(*roms, sep="\n")
            return
        expected = bytes(GRAYS[pixel] for row in picture for pixel in row)
        bridge = make_bridge(work)
        for rom in roms:
            verify(bridge, args.core, rom, work, expected)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Exercise DS stylus input and Game Boy cartridge persistence through RetroBridge."""

import ctypes as c
import os
from contextlib import contextmanager
from pathlib import Path
import struct
import subprocess
import tempfile
import time


PROJECT = Path(__file__).resolve().parents[1]
FIXTURES = PROJECT / ".build" / "fixtures"
CORES = PROJECT / "Cores" / "arm64"
MGBA = CORES / "mgba_libretro.dylib"
MELONDS = CORES / "melondsds_libretro.dylib"
SAVE_RAM, RTC = 0, 1
START, UP, A = 3, 4, 8


class Frame(c.Structure):
    _fields_ = [("pixels", c.c_void_p), ("width", c.c_uint), ("height", c.c_uint),
                ("stride", c.c_size_t), ("sequence", c.c_uint64)]


class Bridge:
    def __init__(self, library: Path, temporary: Path):
        self.library = c.CDLL(str(library))
        self.temporary = temporary
        self.create = self.bind("create", [c.c_char_p] * 4 + [c.c_void_p, c.c_size_t], c.c_void_p)
        self.destroy = self.bind("destroy", [c.c_void_p], None)
        self.run = self.bind("run", [c.c_void_p], c.c_bool)
        self.frame = self.bind("frame", [c.c_void_p], Frame)
        self.memory_size = self.bind("memory_size", [c.c_void_p, c.c_uint], c.c_size_t)
        args = [c.c_void_p, c.c_uint, c.c_void_p, c.c_size_t]
        self.read_memory = self.bind("read_memory", args, c.c_bool)
        self.write_memory = self.bind("write_memory", args, c.c_bool)
        self.set_input = self.bind("set_input", [c.c_void_p, c.c_uint16, c.c_int16, c.c_int16, c.c_bool], None)

    def bind(self, name, arguments, result):
        function = getattr(self.library, "rb_" + name)
        function.argtypes, function.restype = arguments, result
        return function

    @contextmanager
    def boot(self, core: Path, rom: str):
        error = c.create_string_buffer(1024)
        session = self.create(os.fsencode(core), os.fsencode(FIXTURES / rom),
                              os.fsencode(self.temporary), os.fsencode(self.temporary), error, len(error))
        assert session, f"{rom}: {error.value.decode(errors='replace')}"
        try:
            yield session
        finally:
            self.destroy(session)

    def frames(self, session, count):
        for _ in range(count):
            assert self.run(session), "core stopped before delivering all test frames"

    def key(self, session, button):
        self.set_input(session, 1 << button, 0, 0, False)
        self.frames(session, 2)
        self.set_input(session, 0, 0, 0, False)
        self.frames(session, 8)

    def touch(self, session, x, y):
        pointer_x = int((x / 256 * 2 - 1) * 32764)
        pointer_y = int(50 + y / 192 * 32714)
        self.set_input(session, 0, pointer_x, pointer_y, True)
        self.frames(session, 4)
        self.set_input(session, 0, 0, 0, False)
        self.frames(session, 8)

    def pixels(self, session, x, y, width, height):
        frame = self.frame(session)
        assert frame.pixels and x + width <= frame.width and y + height <= frame.height
        return b"".join(c.string_at(frame.pixels + frame.stride * row + x * 4, width * 4)
                        for row in range(y, y + height))

    def read(self, session, memory):
        data = c.create_string_buffer(self.memory_size(session, memory))
        assert len(data) and self.read_memory(session, memory, data, len(data))
        return data.raw

    def write(self, session, memory, data):
        assert self.write_memory(session, memory, data, len(data))


def verify_ds_touch(bridge):
    with bridge.boot(MELONDS, "quina.nds") as session:
        bridge.frames(session, 180)
        frame = bridge.frame(session)
        assert (frame.width, frame.height) == (256, 384), "expected both DS screens"
        bridge.key(session, START)
        bridge.frames(session, 45)
        bridge.touch(session, 110, 50)  # Jogo livre
        bridge.frames(session, 60)
        upper_box = (54, 6, 23, 22)
        lower_box = (54, 219, 23, 22)
        upper_before = bridge.pixels(session, *upper_box)
        lower_before = bridge.pixels(session, *lower_box)
        bridge.frames(session, 27)
        assert bridge.pixels(session, *upper_box) == upper_before, "unstable baseline for the upper guess tile"
        assert bridge.pixels(session, *lower_box) == lower_before, "unstable baseline for the lower input tile"
        bridge.touch(session, 18, 99)  # Q on the lower keyboard
        bridge.frames(session, 15)
        assert bridge.pixels(session, *upper_box) != upper_before, "touch input did not reach the upper guess tile"
        assert bridge.pixels(session, *lower_box) != lower_before, "touch input did not reach the lower input tile"
    print("PASS DS stylus input writes to the two Quina screens")


def verify_sram(bridge):
    rom = "conways-conquerors.gbc"
    save = bridge.temporary / "Conway-test.sav"
    label = (32, 32, 122, 10)
    with bridge.boot(MGBA, rom) as session:
        bridge.frames(session, 180)
        bridge.key(session, START)
        initial_sram = bridge.read(session, SAVE_RAM)
        english = bridge.pixels(session, *label)
        bridge.key(session, UP)
        bridge.key(session, A)  # Toggle English to Spanish
        spanish = bridge.pixels(session, *label)
        written = bridge.read(session, SAVE_RAM)
        assert len(written) == 8192 and written != initial_sram and english != spanish
        save.write_bytes(written)
    with bridge.boot(MGBA, rom) as session:
        bridge.write(session, SAVE_RAM, save.read_bytes())
        bridge.frames(session, 180)
        bridge.key(session, START)
        assert bridge.read(session, SAVE_RAM) == written, "battery save changed during cold restore"
        assert bridge.pixels(session, *label) == spanish, "language setting failed to survive cold restore"
    print("PASS GBC in-game language selection survives export and cold restore of 8192-byte SRAM")


def verify_rtc(bridge):
    rom = "rtc3test.gb"
    clock = bridge.temporary / "Clock-test.rtc"
    with bridge.boot(MGBA, rom) as session:
        bridge.frames(session, 1)
        initialized = bridge.read(session, RTC)
        assert len(initialized) == 48, "unexpected mGBA RTC size"
        regs = struct.unpack("<10IQ", initialized)
        assert abs(regs[-1] - time.time()) < 20, "cold RTC needs a valid last-latch timestamp"
        clock.write_bytes(struct.pack("<10IQ", 12, 34, 10, 0, 0, 12, 34, 10, 0, 0, regs[-1]))
    with bridge.boot(MGBA, rom) as session:
        imported = clock.read_bytes()
        bridge.write(session, RTC, imported)
        bridge.frames(session, 180)
        assert bridge.read(session, RTC) == imported, "core discarded imported RTC data on first frame"
        bridge.key(session, A)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            bridge.frames(session, 1)
            status = bridge.pixels(session, 125, 14, 35, 12)
            green = any(status[index + 1] > max(status[index], status[index + 2]) + 64
                        for index in range(0, len(status), 4))
            if green:
                break
            time.sleep(1 / 60)
        else:
            raise AssertionError("the RTC-on status in rtc3test did not turn green")
    print("PASS GB RTC cold initialization, import, and active clock status")


def main():
    with tempfile.TemporaryDirectory(prefix="handheld-fixture-checks-") as directory:
        temporary = Path(directory)
        library = temporary / "RetroBridge.dylib"
        source = PROJECT / "Sources" / "RetroBridge"
        subprocess.run(["xcrun", "clang", "-dynamiclib", "-O2", "-I", str(source / "include"),
                        str(source / "RetroBridge.c"), "-o", str(library)], check=True)
        bridge = Bridge(library, temporary)
        verify_ds_touch(bridge)
        verify_sram(bridge)
        verify_rtc(bridge)


if __name__ == "__main__":
    main()

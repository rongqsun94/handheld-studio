#!/usr/bin/env python3
"""Run public GB/GBC samples through each Game Boy model in the native bridge."""

from contextlib import contextmanager
import ctypes as C
import os
from pathlib import Path
import runpy
import struct
import subprocess
import tempfile
import time


FIXTURE_TEST = runpy.run_path(str(Path(__file__).with_name("fixture-behavior.py")))
PROJECT = FIXTURE_TEST["PROJECT"]
FIXTURES = FIXTURE_TEST["FIXTURES"]
BUNDLED_CORES = PROJECT / "dist" / "Handheld Studio.app" / "Contents" / "Resources" / "Cores" / "arm64"
DMG = b"Game Boy"
GBC = b"Game Boy Color"
SGB = b"Super Game Boy"
START, UP, A = FIXTURE_TEST["START"], FIXTURE_TEST["UP"], FIXTURE_TEST["A"]


class ModelBridge(FIXTURE_TEST["Bridge"]):
    def __init__(self, library, temporary):
        super().__init__(library, temporary)
        self.create_model = self.bind("create_game_boy", [C.c_char_p] * 5 + [C.c_bool, C.c_void_p, C.c_size_t], C.c_void_p)
        self.reset = self.bind("reset", [C.c_void_p], None)

    def open(self, core, rom, model, border, error):
        arguments = [os.fsencode(path) for path in (core, FIXTURES / rom, self.temporary, self.temporary)]
        return self.create_model(*arguments, model, border, error, len(error))

    @contextmanager
    def boot(self, core, rom, model=None, border=False):
        if model is None:
            with super().boot(core, rom) as session:
                yield session
            return
        error = C.create_string_buffer(1024)
        session = self.open(core, rom, model, border, error)
        assert session, f"{rom}, {model}: {error.value.decode(errors='replace')}"
        try:
            yield session
        finally:
            self.destroy(session)


def picture(bridge, session, width, height):
    bridge.frames(session, 400)
    frame = bridge.frame(session)
    assert (frame.width, frame.height) == (width, height)
    return bridge.pixels(session, 0, 0, width, height)


def verify_models(bridge, core):
    rom = "libbet.gb"
    with bridge.boot(core, rom) as session:
        automatic = picture(bridge, session, 160, 144)
    with bridge.boot(core, rom, DMG) as session:
        dmg = picture(bridge, session, 160, 144)
    with bridge.boot(core, rom, GBC) as session:
        gbc = picture(bridge, session, 160, 144)
    with bridge.boot(core, rom, SGB) as session:
        sgb = picture(bridge, session, 160, 144)
        viewport = bridge.pixels(session, 0, 8, 160, 128)
        bridge.reset(session)
        assert picture(bridge, session, 160, 144) == sgb
    with bridge.boot(core, rom, SGB, border=True) as session:
        bordered = picture(bridge, session, 256, 224)
        # Libbet overlays rounded border corners onto the outer few rows.
        assert bridge.pixels(session, 48, 48, 160, 128) == viewport, "border changed the guest viewport"
        border_pixels = memoryview(bridge.pixels(session, 0, 0, 256, 40)).cast("I")
        assert len(set(border_pixels)) >= 3, "Libbet's uploaded border artwork was not rendered"
        bridge.reset(session)
        assert picture(bridge, session, 256, 224) == bordered
    with bridge.boot(core, rom) as session:
        assert picture(bridge, session, 160, 144) == automatic == gbc
    assert len({dmg, gbc, sgb}) == 3
    print("PASS Libbet uses distinct DMG, GBC and SGB palettes. Its 256×224 border survives hard reset and stays out of automatic mode.")


def verify_battery(bridge, core):
    rom = "conways-conquerors.gbc"
    label = (32, 32, 122, 10)
    with bridge.boot(core, rom, DMG) as session:
        bridge.frames(session, 180)
        bridge.key(session, START)
        english = bridge.pixels(session, *label)
        bridge.key(session, UP)
        bridge.key(session, A)
        spanish = bridge.pixels(session, *label)
        assert spanish != english
        save = bridge.read(session, 0)
        assert len(save) == 8192
    with bridge.boot(core, rom, GBC) as session:
        bridge.write(session, 0, save)
        bridge.frames(session, 180)
        bridge.key(session, START)
        assert bridge.read(session, 0) == save
        bridge.key(session, UP)
        bridge.key(session, A)
        restored_english = bridge.read(session, 0)
        assert restored_english != save
    with bridge.boot(core, rom, DMG) as session:
        bridge.write(session, 0, restored_english)
        bridge.frames(session, 180)
        bridge.key(session, START)
        assert bridge.pixels(session, *label) == english
    print("PASS Conway's Conquerors exchanged its actual 8 KiB language save through DMG → GBC → DMG cold boots.")


def verify_clock(bridge, core):
    rom = "rtc3test.gb"
    with bridge.boot(core, rom, DMG) as session:
        bridge.frames(session, 1)
        initial = bridge.read(session, 1)
        assert len(initial) == 48 and abs(struct.unpack("<10IQ", initial)[-1] - time.time()) < 20
    clock = struct.pack("<10IQ", 12, 34, 10, 0, 0, 12, 34, 10, 0, 0, int(time.time()))
    with bridge.boot(core, rom, GBC) as session:
        bridge.write(session, 1, clock)
        assert bridge.read(session, 1) == clock
        # rtc3test writes clock registers during its own tests. The carry guest
        # in mbc3-rtc-carry-behavior.py verifies imported registers after boot.
        bridge.frames(session, 180)
        bridge.key(session, A)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            bridge.frames(session, 1)
            status = bridge.pixels(session, 125, 14, 35, 12)
            if any(status[i + 1] > max(status[i], status[i + 2]) + 64 for i in range(0, len(status), 4)):
                break
            time.sleep(1 / 60)
        else:
            raise AssertionError("rtc3test did not report an active clock after changing model")
    print("PASS rtc3test initialized the MBC3 clock in DMG mode and ran with imported clock data in GBC mode.")


def verify_rejections(bridge, core):
    for rom, model, message in (
        ("libbet.gb", b"Imaginary Game Boy", "有效"),
        ("cgb-acid2.gbc", DMG, "需要 Game Boy Color"),
        ("cgb-acid2.gbc", SGB, "需要 Game Boy Color"),
        ("varooom-3d.gba", GBC, "适用于 GB 和 GBC"),
    ):
        error = C.create_string_buffer(1024)
        assert not bridge.open(core, rom, model, True, error)
        assert message in error.value.decode(), error.value
    with bridge.boot(core, "cgb-acid2.gbc", GBC) as session:
        picture(bridge, session, 160, 144)
    print("PASS invalid model names, CGB-only mismatches and GBA cartridges are rejected without retaining the session.")


def main():
    core = BUNDLED_CORES / "mgba_cheats_libretro.dylib"
    assert core.is_file(), "Build the Mac app before running this test."
    with tempfile.TemporaryDirectory(prefix="handheld-game-boy-model-") as directory:
        temporary = Path(directory)
        library = temporary / "RetroBridge.dylib"
        subprocess.run([PROJECT / "Scripts/clang-retro-bridge.sh", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
                        "-o", library], check=True)
        bridge = ModelBridge(library, temporary)
        verify_rejections(bridge, core)
        verify_models(bridge, core)
        verify_battery(bridge, core)
        verify_clock(bridge, core)


if __name__ == "__main__":
    main()

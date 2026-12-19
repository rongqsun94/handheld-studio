#!/usr/bin/env python3
"""Check the transfer receiver's reset, inserted cart, settings, and working save."""

import argparse
import ctypes as C
import os
from pathlib import Path
import runpy
import shutil
import struct
import tempfile


TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
CARTRIDGE = runpy.run_path(str(TESTS / "ds-cartridge-behavior.py"))
FIXTURE = runpy.run_path(str(TESTS / "build-ds-download-play-fixture.py"))
CORE_NAME = "melondsds_unified_libretro.dylib"


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def start(bridge, core, rom, system, saves, receiver):
    error = C.create_string_buffer(1024)
    session = bridge.rb_create_ds_transfer(os.fsencode(core), os.fsencode(rom), os.fsencode(system),
                                          os.fsencode(saves), receiver, True, error, len(error))
    return session, error.value.decode(errors="replace")


def guest_words(ram, addr, count):
    return struct.unpack_from(f"<{count}I", ram, addr - 0x02000000)


def run_role(bridge, core, fixture, label, receiver):
    profile = fixture.parent / label
    system = profile / "system"
    saves = profile / "saves"
    shutil.copytree(fixture / "system", system)
    saves.mkdir()
    probe = "slot1-probe" if receiver else "host-probe"
    seed = (fixture / f"{probe}.sav").read_bytes()
    session, error = start(bridge, core, fixture / f"{probe}.nds", system, saves, receiver)
    assert session, (label, error)
    try:
        assert not bridge.rb_snapshots_supported(session), "Download Play must block raw snapshots"
        assert bridge.rb_state_size(session) == 0
        assert bridge.rb_memory_size(session, 0) == len(seed), "receiver must keep its source cartridge mounted"
        assert bridge.rb_write_memory(session, 0, seed, len(seed)), "could not seed game save"
        for _ in range(50):
            assert bridge.rb_run(session), f"{label} role failed to advance"
        ram_size = bridge.rb_memory_size(session, 2)
        assert ram_size == 4 * 1024 * 1024, "transfer should use DS mode"
        ram = C.create_string_buffer(ram_size)
        assert bridge.rb_read_memory(session, 2, ram, len(ram))
        mode, chip, seed_byte, written, completed = guest_words(ram, FIXTURE["RESULT"], 5)
        assert mode == FIXTURE["RESET_MARKER" if receiver else "DIRECT_MARKER"], (label, hex(mode))
        assert chip == (0x000100C2 if receiver else 0x400100C2) and seed_byte == FIXTURE["SEED_BYTE"], (label, chip, seed_byte)
        assert completed == FIXTURE["COMPLETED"], (label, completed)
        assert written == (FIXTURE["RESULT_BYTE"] if receiver else 0xFF), (label, written)
        if receiver:
            settings = guest_words(ram, FIXTURE["SETTINGS_RESULT"], 3)
            assert settings == (1, 2, FIXTURE["COMPLETED"]), (label, settings)
        updated = C.create_string_buffer(len(seed))
        assert bridge.rb_read_memory(session, 0, updated, len(updated)), "could not read working Flash"
        expected = bytearray(seed)
        if receiver:
            expected[FIXTURE["FLASH_ADDRESS"] + 1] = FIXTURE["RESULT_BYTE"]
        assert updated.raw == expected, f"unexpected save change in {label}"
        frame = bridge.rb_frame(session)
        assert frame.pixels and (frame.width, frame.height) == (256, 384), f"missing {label} game frame"
        pixel = C.string_at(frame.pixels, 4)
        assert pixel == (b"\x00\xdb\x00\xff" if receiver else b"\x00\x00\xb2\xff"), (label, pixel)
    finally:
        bridge.rb_destroy(session)
    print(f"PASS {label}: distinct frame, Slot-1 chip ID 0x{chip:08X}, seeded Flash byte 0x{seed_byte:02X}, "
          f"following Flash byte 0x{written:02X}" + (", both firmware autostart bits clear" if receiver else ""))


def main(core):
    assert core.is_file(), core
    with tempfile.TemporaryDirectory(prefix="hhs-ds-download-play-") as scratch:
        work = Path(scratch)
        fixture = work / "fixture"
        FIXTURE["build"](fixture)
        original = {path: path.read_bytes() for path in fixture.rglob("*") if path.is_file()}
        bridge = CARTRIDGE["bridge_at"](work)
        bridge.rb_create_ds_transfer.argtypes = [C.c_char_p] * 4 + [C.c_bool, C.c_bool, C.c_void_p, C.c_size_t]
        bridge.rb_create_ds_transfer.restype = C.c_void_p
        bridge.rb_frame.argtypes, bridge.rb_frame.restype = [C.c_void_p], Frame
        bridge.rb_snapshots_supported.argtypes, bridge.rb_snapshots_supported.restype = [C.c_void_p], C.c_bool
        bridge.rb_state_size.argtypes, bridge.rb_state_size.restype = [C.c_void_p], C.c_size_t
        empty = work / "without-firmware"
        empty.mkdir()
        session, error = start(bridge, core, fixture / "slot1-probe.nds", empty, empty, True)
        if session:
            bridge.rb_destroy(session)
        assert not session and "Download Play requires" in error, error
        print("PASS receiver rejects a missing firmware profile without booting the cart")
        run_role(bridge, core, fixture, "receiver", True)
        run_role(bridge, core, fixture, "host", False)
        assert all(path.read_bytes() == data for path, data in original.items()), "test assets changed"
        print("PASS original fixture system images, ROM and save are unchanged")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path, nargs="?", default=ROOT / "Cores" / os.uname().machine / CORE_NAME)
    args = parser.parse_args()
    main(args.core.resolve())

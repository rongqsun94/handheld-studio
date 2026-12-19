#!/usr/bin/env python3
"""Compare original cartridge snapshots in the paired pre-merge and unified mGBA builds."""

import argparse
import ctypes as C
from pathlib import Path
import runpy
import tempfile


ROOT = Path(__file__).resolve().parents[1]
READER = runpy.run_path(str(ROOT / "Tests/gba-ereader-behavior.py"))
CHEATS = runpy.run_path(str(ROOT / "Tests/cheat-behavior.py"))


def configure_bridge(work):
    bridge = READER["make_bridge"](work)
    pointer = C.c_void_p
    for name, args, result in (
        ("probe_ereader_core", [C.c_char_p], C.c_bool),
        ("state_size", [pointer], C.c_size_t),
        ("save_state", [pointer, pointer, C.c_size_t], C.c_bool),
        ("load_state", [pointer, pointer, C.c_size_t], C.c_bool),
        ("set_cheat", [pointer, C.c_uint, C.c_bool, C.c_char_p], C.c_bool),
        ("clear_cheats", [pointer], C.c_bool),
    ):
        function = getattr(bridge, f"rb_{name}")
        function.argtypes, function.restype = args, result
    return bridge


def memory(bridge, session, region):
    size = bridge.rb_memory_size(session, region)
    assert size > 0
    data = (C.c_ubyte * size)()
    assert bridge.rb_read_memory(session, region, data, size)
    return data


def next_picture(bridge, session):
    for buttons in (0, CHEATS["JOYPAD_A"], 0):
        bridge.rb_set_input(session, buttons, 0, 0, False)
        assert bridge.rb_run(session)
    frame = bridge.rb_frame(session)
    assert frame.pixels and frame.height and frame.stride
    return frame.width, frame.height, C.string_at(frame.pixels, frame.height * frame.stride)


def verify_transfer(bridge, origin, target, unified, rom, work):
    with READER["start"](bridge, origin, [rom], work / "origin") as session:
        assert bridge.rb_snapshots_supported(session)
        assert bridge.rb_probe_ereader_core(bytes(unified))
        READER["run"](bridge, session, 20)
        assert bridge.rb_ereader_pending(session, 0) == -1
        code = b"3203F000 00A5" if rom.suffix == ".gba" else b"01A500C1"
        assert bridge.rb_set_cheat(session, 0, True, code)
        READER["run"](bridge, session, 3)
        assert bridge.rb_clear_cheats(session)
        assert memory(bridge, session, 0)[0] == 0xA5
        size = bridge.rb_state_size(session)
        assert size > 0
        state = C.create_string_buffer(size)
        assert bridge.rb_save_state(session, state, size)
        expected_ram = bytes(memory(bridge, session, 2))
        expected_picture = next_picture(bridge, session)
    with READER["start"](bridge, target, [rom], work / "target") as session:
        assert bridge.rb_snapshots_supported(session)
        READER["run"](bridge, session, 5)
        save = memory(bridge, session, 0)
        assert save[0] != 0xA5
        save[-1] = 0x5A
        assert bridge.rb_write_memory(session, 0, save, len(save))
        assert bridge.rb_load_state(session, state, size)
        assert bytes(memory(bridge, session, 0)) == bytes(save)
        assert bytes(memory(bridge, session, 2)) == expected_ram
        assert next_picture(bridge, session) == expected_picture


def verify(legacy, unified):
    with tempfile.TemporaryDirectory(prefix="handheld-unified-mgba-") as temporary:
        work = Path(temporary)
        bridge = configure_bridge(work)
        assert not bridge.rb_probe_ereader_core(bytes(legacy))
        assert bridge.rb_probe_ereader_core(bytes(unified))
        reader, _ = READER["build_fixtures"](work, work / "reader-fixtures")
        with READER["start"](bridge, unified, [reader], work / "reader") as session:
            assert bridge.rb_ereader_pending(session, 0) == -1
            assert not bridge.rb_snapshots_supported(session) and bridge.rb_state_size(session) == 0
            READER["run"](bridge, session, 5)
            assert bridge.rb_ereader_pending(session, 0) == 0
            assert not bridge.rb_snapshots_supported(session)
        print("PASS e-Reader snapshot exclusion applies before deferred boot, and scanner starts after boot")

        for rom in (CHEATS["make_gb"](work, False), CHEATS["make_gb"](work, True), CHEATS["make_gba"](work)):
            for direction, origin, target in (("forward", legacy, unified), ("reverse", unified, legacy)):
                profile = work / (rom.suffix[1:] + "-" + direction)
                profile.mkdir()
                verify_transfer(bridge, origin, target, unified, rom, profile)
            print(f"PASS {rom.suffix[1:].upper()} preserves the battery and restores working RAM and pixels in both directions")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--legacy", type=Path, required=True)
    parser.add_argument("--unified", type=Path, required=True)
    arguments = parser.parse_args()
    verify(arguments.legacy.resolve(), arguments.unified.resolve())

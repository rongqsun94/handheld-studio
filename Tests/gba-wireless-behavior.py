#!/usr/bin/env python3
"""Run the two original RFU cartridges through Handheld Studio's native bridge."""

import argparse
import ctypes as C
import os
from pathlib import Path
import runpy
import struct
import subprocess
import sys
import tempfile

LINK = runpy.run_path(str(Path(__file__).with_name("gba-link-behavior.py")))
ROOT = LINK["ROOT"]
TX = (0x484F5354, 0x434C4E54)


def open_pair(entry, core, roms, work, error):
    return entry(*(os.fsencode(path) for path in (core, *roms, work, work)), error, len(error))


def read_results(bridge, session, batteries):
    results = []
    for slot, (memory_id, storage) in enumerate(zip(LINK["SAVE_IDS"], batteries)):
        assert bridge.rb_read_memory(session, memory_id, storage, len(storage))
        magic, role, stage, sent, received, device = struct.unpack_from("<4sBB2xIII", storage)
        assert (magic, role, sent) == (b"RFU1", slot, TX[slot]), (magic, role, stage, sent)
        results.append((stage, received, device))
    return results


def verify_picture(frame, output):
    assert (frame.width, frame.height) == (480, 160), (frame.width, frame.height)
    for x in (12, 252):
        offset = frame.pixels + 48 * frame.stride + 4 * x
        r, g, b, _ = C.string_at(offset, 4)
        assert r < 130 and g > 160 and b < 160, (x, r, g, b)
    if output:
        pixels = bytearray()
        for y in range(frame.height):
            rgba = C.string_at(frame.pixels + y * frame.stride, 4 * frame.width)
            rgb = bytearray(frame.width * 3)
            for channel in range(3):
                rgb[channel::3] = rgba[channel::4]
            pixels.extend(rgb)
        output.write_bytes(b"P6\n480 160\n255\n" + pixels)


def ready(bridge, session):
    batteries = []
    for memory_id in LINK["SAVE_IDS"]:
        size = bridge.rb_memory_size(session, memory_id)
        assert size >= 20, size
        batteries.append((C.c_ubyte * size)())
    for _ in range(30):
        assert bridge.rb_run(session)
    assert read_results(bridge, session, batteries) == [(1, 0, 0), (1, 0, 0)]
    return batteries


def press_a(bridge, session):
    # Each cartridge starts its own adapter login through its own input port.
    bridge.rb_set_input(session, LINK["JOYPAD_A"], 0, 0, False)
    bridge.rb_set_second_input(session, LINK["JOYPAD_A"])
    for _ in range(10):
        assert bridge.rb_run(session)
    bridge.rb_set_input(session, 0, 0, 0, False)
    bridge.rb_set_second_input(session, 0)


def check_cable(bridge, core, roms, work, error):
    session = open_pair(bridge.rb_create_with_gba_link, core, roms, work, error)
    assert session, error.value.decode()
    try:
        batteries = ready(bridge, session)
        press_a(bridge, session)
        for _ in range(120):
            assert bridge.rb_run(session)
        assert read_results(bridge, session, batteries) == [(0x81, 0, 0), (0x81, 0, 0)]
    finally:
        bridge.rb_destroy(session)


def exchange(bridge, session):
    batteries = ready(bridge, session)
    press_a(bridge, session)
    for frame in range(2600):
        assert bridge.rb_run(session)
        if frame % 6:
            continue
        results = read_results(bridge, session, batteries)
        assert all(stage < 0x80 for stage, _, _ in results), results
        if all(stage == 7 for stage, _, _ in results):
            break
    else:
        raise AssertionError(f"RFU exchange timed out: {results}")

    assert tuple(received for _, received, _ in results) == TX[::-1], results
    assert all(device for _, _, device in results), results
    for _ in range(3):
        assert bridge.rb_run(session)


def verify(core, legacy, roms, work, output):
    bridge = LINK["make_bridge"](work)
    start = bridge.rb_create_with_gba_wireless
    start.argtypes = bridge.rb_create_with_gba_link.argtypes
    start.restype = C.c_void_p
    error = C.create_string_buffer(1024)

    if legacy:
        assert not open_pair(start, legacy, roms, work, error), "Legacy cable-only core began an RFU session"
        assert error.value, "Expected an error for the legacy cable-only core"
    check_cable(bridge, core, roms, work, error)

    session = open_pair(start, core, roms, work, error)
    assert session, error.value.decode()
    try:
        assert not bridge.rb_snapshots_supported(session)
        exchange(bridge, session)
        verify_picture(bridge.rb_frame(session), None)
        bridge.rb_reset(session)
        exchange(bridge, session)
        verify_picture(bridge.rb_frame(session), output)
        print(f"GBA wireless adapter verified (480×160, host received {TX[1]:08X}, "
              f"client received {TX[0]:08X} before and after reset; both cartridge save records matched; "
              "ordinary cable mode had no RFU).")
    finally:
        bridge.rb_destroy(session)


def main():
    cores = ROOT / "Cores" / os.uname().machine
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=cores / "mgba_splitscreen_libretro.dylib")
    parser.add_argument("--legacy-core", type=Path, help="optionally verify rejection of a cable-only core")
    parser.add_argument("--rom-dir", type=Path, help="use an already-built original fixture pair")
    parser.add_argument("--frame", type=Path, help="write a PPM of the verified dual screen")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="handheld-gba-wireless-") as temporary:
        work = Path(temporary)
        rom_dir = args.rom_dir or work / "roms"
        if not args.rom_dir:
            subprocess.run([sys.executable, ROOT / "Tests/build-gba-rfu-guests.py", "--output", rom_dir], check=True)
        roms = [rom_dir / filename for filename in ("RFU-Host.gba", "RFU-Client.gba")]
        legacy = args.legacy_core.resolve() if args.legacy_core else None
        verify(args.core.resolve(), legacy, roms, work, args.frame)


if __name__ == "__main__":
    main()

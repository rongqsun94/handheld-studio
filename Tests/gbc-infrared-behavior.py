#!/usr/bin/env python3
"""Verify two native GBC infrared ports through the same bridge used by the app."""

import argparse
import ctypes as C
from pathlib import Path
import runpy
import subprocess
import tempfile


LINK_TEST = runpy.run_path(str(Path(__file__).with_name("gb-link-behavior.py")))
MAKE_BRIDGE = LINK_TEST["make_bridge"]
MAKE_SERIAL_CARTRIDGE = LINK_TEST["make_rom"]
READ_MEMORY = LINK_TEST["read_memory"]
START = LINK_TEST["start"]
COLOR_MARKS = LINK_TEST["color_marks"]
RGBDS = LINK_TEST["RGBDS"]
CORES = LINK_TEST["CORES"]
SAVE_IDS = LINK_TEST["SAVE_IDS"]
JOYPAD_A = LINK_TEST["JOYPAD_A"]
JOYPAD_B = LINK_TEST["JOYPAD_B"]
GUEST = Path(__file__).with_name("gbc-infrared-guest.asm")
CGB = ord("C")
DMG = ord("D")


def make_infrared_cartridge(directory, obj, name, title, color):
    rom = directory / name
    subprocess.run([RGBDS / "rgblink", "-o", rom, obj], check=True)
    args = [RGBDS / "rgbfix", "-v", "-p", "0", "-t", title, "-m", "0x03", "-r", "2"]
    if color:
        args.append("-C")
    subprocess.run([*args, rom], check=True)
    return rom


def make_infrared_cartridges(directory, obj):
    directory.mkdir(parents=True, exist_ok=True)
    subprocess.run([RGBDS / "rgbasm", "-o", obj, GUEST], check=True)
    return (make_infrared_cartridge(directory, obj, "Infrared-A.gbc", "IR PLAYER ONE", True),
            make_infrared_cartridge(directory, obj, "Infrared-B.gbc", "IR PLAYER TWO", True))


def infrared_entry(bridge):
    entry = bridge.rb_create_with_gbc_infrared
    entry.argtypes = [C.c_char_p] * 5 + [C.c_void_p, C.c_size_t]
    entry.restype = C.c_void_p
    return entry


def run(bridge, session, count):
    for _ in range(count):
        assert bridge.rb_run(session), "SameBoy stopped running the two cartridges"


def press(bridge, session, left=0, right=0):
    bridge.rb_set_input(session, left, 0, 0, False)
    bridge.rb_set_second_input(session, right)


def registers(bridge, session):
    return tuple(bytes(READ_MEMORY(bridge, session, id)[:5]) for id in SAVE_IDS)


def boot(bridge, entry, core, roms, work):
    error = C.create_string_buffer(1024)
    session = START(entry, core, roms, work, error)
    assert session, error.value.decode()
    run(bridge, session, 250)
    return session


def expect_quiet(guest, model):
    assert guest[0] == model and guest[1:4] == bytes(3), guest.hex()
    if model == CGB:
        assert guest[4] & 0xc3 == 0xc2, guest.hex()
    else:
        assert guest[4] == 0xff, guest.hex()


def transmit(bridge, session, sender):
    receiver = 1 - sender
    before = registers(bridge, session)
    press(bridge, session, JOYPAD_A if sender == 0 else 0, JOYPAD_A if sender == 1 else 0)
    run(bridge, session, 20)
    active = registers(bridge, session)
    assert active[sender][3] == 1, active
    assert active[sender][1] == before[sender][1], (before, active)
    assert active[receiver][1] > before[receiver][1], (before, active)

    press(bridge, session)
    run(bridge, session, 3)
    quiet = registers(bridge, session)
    run(bridge, session, 15)
    assert registers(bridge, session) == quiet, "IR reception continued after the emitter was released"
    assert all(side[2] == 0 for side in quiet), quiet


def verify_two_way(bridge, entry, core, roms, work, frame_output=None):
    session = boot(bridge, entry, core, roms, work)
    try:
        assert not bridge.rb_snapshots_supported(session)
        for guest in registers(bridge, session):
            expect_quiet(guest, CGB)
        ready_colors = COLOR_MARKS(bridge.rb_frame(session))
        transmit(bridge, session, 0)
        sent_colors = COLOR_MARKS(bridge.rb_frame(session))
        assert all(a != b for a, b in zip(ready_colors, sent_colors)), (ready_colors, sent_colors)
        assert sent_colors[0] != sent_colors[1], sent_colors
        if frame_output:
            frame = bridge.rb_frame(session)
            row_width = frame.width * 4
            pixels = b"".join(C.string_at(frame.pixels + y * frame.stride, row_width)
                              for y in range(frame.height))
            rgb = bytearray(frame.width * frame.height * 3)
            for channel in range(3):
                rgb[channel::3] = pixels[channel::4]
            frame_output.write_bytes(f"P6\n{frame.width} {frame.height}\n255\n".encode() + rgb)

        transmit(bridge, session, 1)
        press(bridge, session, left=JOYPAD_A)
        run(bridge, session, 9)
    finally:
        bridge.rb_destroy(session)

    session = boot(bridge, entry, core, roms, work)
    try:
        for guest in registers(bridge, session):
            expect_quiet(guest, CGB)
    finally:
        bridge.rb_destroy(session)


def verify_mixed_pair(bridge, infrared, core, roms, work, mono_index):
    error = C.create_string_buffer(1024)
    assert not START(infrared, core, roms, work, error), "IR-only accepted a monochrome cartridge"
    assert b"GBC" in error.value or b"Color" in error.value, error.value

    session = boot(bridge, bridge.rb_create_with_gb_link, core, roms, work)
    try:
        guests = registers(bridge, session)
        expect_quiet(guests[mono_index], DMG)
        expect_quiet(guests[1 - mono_index], CGB)
        press(bridge, session, JOYPAD_A, JOYPAD_A)
        run(bridge, session, 30)
        guests = registers(bridge, session)
        assert all(guest[1] == 0 and guest[3] == 1 for guest in guests), guests
        press(bridge, session)
        run(bridge, session, 10)
        assert all(guest[1] == 0 and guest[2] == 0 for guest in registers(bridge, session)), guests
    finally:
        bridge.rb_destroy(session)


def verify_infrared_bytes(bridge, infrared, core, roms, work):
    session = boot(bridge, infrared, core, roms, work)
    try:
        for sender, word in enumerate((0xa6, 0x79)):
            receiver = 1 - sender
            decoded = 0
            # Send eight fixed-duration windows through the guests. An active
            # window has a train of infrared pulses and a silent guard interval.
            for shift in reversed(range(8)):
                before = registers(bridge, session)
                emitting = bool(word & (1 << shift))
                press(bridge, session, JOYPAD_A if emitting and sender == 0 else 0,
                      JOYPAD_A if emitting and sender == 1 else 0)
                run(bridge, session, 4)
                observed = registers(bridge, session)
                assert observed[sender][1] == before[sender][1], (sender, before, observed)
                assert observed[receiver][1] < 0xff, "CGB guest IR edge counter saturated"
                decoded = (decoded << 1) | (observed[receiver][1] > before[receiver][1])
                press(bridge, session)
                run(bridge, session, 3)
                assert all(guest[2] == 0 for guest in registers(bridge, session))
            assert decoded == word, (sender, hex(word), hex(decoded))
    finally:
        bridge.rb_destroy(session)


def verify_no_serial_in_ir_mode(bridge, infrared, core, work):
    roms = tuple(MAKE_SERIAL_CARTRIDGE(work, side, True) for side in range(2))
    for entry, wired in ((bridge.rb_create_with_gb_link, True), (infrared, False)):
        session = boot(bridge, entry, core, roms, work)
        try:
            press(bridge, session, JOYPAD_A, JOYPAD_B)
            run(bridge, session, 100)
            saves = [READ_MEMORY(bridge, session, id) for id in SAVE_IDS]
            assert tuple(save[0] for save in saves) == LINK_TEST["SEEDS"]
            expected = tuple(reversed(LINK_TEST["WORDS"])) if wired else (0xff, 0xff)
            assert tuple(save[1] for save in saves) == expected, (wired, [save[1] for save in saves])
        finally:
            bridge.rb_destroy(session)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=CORES / "sameboy_libretro.dylib")
    parser.add_argument("--emit-dir", type=Path, help="copy both original CGB guests here for manual testing")
    parser.add_argument("--frame", type=Path, help="save the confirmed red-emitter/green-receiver frame as a PPM")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="handheld-gbc-ir-") as directory:
        work = Path(directory)
        obj = work / "infrared.o"
        roms = make_infrared_cartridges(args.emit_dir or work, obj)
        mono = make_infrared_cartridge(work, obj, "Infrared-Mono.gb", "IR MONO", False)
        bridge = MAKE_BRIDGE(work)
        infrared = infrared_entry(bridge)
        verify_two_way(bridge, infrared, args.core, roms, work, args.frame)
        verify_two_way(bridge, bridge.rb_create_with_gb_link, args.core, roms, work)
        verify_infrared_bytes(bridge, infrared, args.core, roms, work)
        verify_no_serial_in_ir_mode(bridge, infrared, args.core, work)
        verify_mixed_pair(bridge, infrared, args.core, (mono, roms[1]), work, 0)
        verify_mixed_pair(bridge, infrared, args.core, (roms[0], mono), work, 1)
        print("GBC↔GBC received pulses and distinct bytes (A6 and 79) both ways, and cleared after release/reopen.")
        print("Explicit infrared keeps the serial cable disconnected. Existing cable mode and mixed GB/GBC passed.")


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Build original GB/GBC diagnostics and test a two-cartridge SameBoy link through RetroBridge."""

import ctypes as C
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORES = ROOT / "Cores" / os.uname().machine
RGBDS = ROOT / ".build" / "rgbds-v1.0.4"
SAVE_IDS = (0, 3)
RTC_IDS = (1, 4)
JOYPAD_A = 1 << 8
JOYPAD_B = 1 << 0
WORDS = (0x47, 0xA6)
SEEDS = (0x35, 0xC6)
RTC_SECONDS = (23, 41)
RTC_MINUTES = (11, 37)
RTC_MARKER = 0x6D

ASM = """
SECTION "Header", ROM0[$100]
    nop
    jp start
    ds $150 - @, 0

SECTION "Program", ROM0[$150]
start:
    di
    ld a, $0a
    ld [$0000], a
    xor a
    ld [$4000], a
    ld a, [$a000]
    cp {seed}
    jr z, check_marker
    cp $ff                    ; a new cartridge can initialize its own battery
    jp nz, idle
    ld a, {seed}
    ld [$a000], a
check_marker:
    ld a, [$a002]
    cp {clock_marker}
    jr z, verify_clock

    ; Freeze and set a per-cartridge clock on its first boot.
    ld a, $0c
    ld [$4000], a
    ld a, $40
    ld [$a000], a
    ld a, $08
    ld [$4000], a
    ld a, {seconds}
    ld [$a000], a
    ld a, $09
    ld [$4000], a
    ld a, {minutes}
    ld [$a000], a
verify_clock:
    xor a
    ld [$6000], a
    inc a
    ld [$6000], a
    ld a, $08
    ld [$4000], a
    ld a, [$a000]
    cp {seconds}
    jp nz, idle
    ld a, $09
    ld [$4000], a
    ld a, [$a000]
    cp {minutes}
    jp nz, idle
    xor a
    ld [$4000], a

    ; Render a blank background with an identifiable palette after exchange.
    call wait_vblank
    xor a
    ldh [$ff40], a
    ld hl, $8000
    ld b, 16
clear_tile:
    ld [hli], a
    dec b
    jr nz, clear_tile
    ld hl, $9800
    ld bc, 1024
clear_map:
    xor a
    ld [hli], a
    dec bc
    ld a, b
    or c
    jr nz, clear_map
    ld a, $e4
    ldh [$ff47], a
    ld a, $91
    ldh [$ff40], a

    ; Each cartridge requires its own controller button.
    ld a, $10
    ldh [$ff00], a
wait_keys:
    ldh a, [$ff00]
    and 3
    cp {keys}
    jr nz, wait_keys

transfer:
    call wait_vblank
    ld a, {sending}
    ldh [$ff01], a
    ld a, {control}
    ldh [$ff02], a
transfer_busy:
    ldh a, [$ff02]
    bit 7, a
    jr nz, transfer_busy
    ldh a, [$ff01]
    cp {receiving}
    jr nz, transfer
    ld [$a001], a
    ld a, {clock_marker}
    ld [$a002], a

    IF {cgb}
        call wait_vblank
        ld a, $80
        ldh [$ff68], a
        ld a, {color_low}
        ldh [$ff69], a
        ld a, {color_high}
        ldh [$ff69], a
    ELSE
        ld a, {shade}
        ldh [$ff47], a
    ENDC

    ; Emit a square wave on one stereo channel per player.
    ld a, $80
    ldh [$ff26], a
    ld a, $77
    ldh [$ff24], a
    ld a, {pan}
    ldh [$ff25], a
    ld a, $80
    ldh [$ff11], a
    ld a, $f0
    ldh [$ff12], a
    ld a, {pitch}
    ldh [$ff13], a
    ld a, $87
    ldh [$ff14], a
idle:
    jr idle

wait_vblank:
    ldh a, [$ff44]
    cp 144
    jr nc, wait_vblank
wait_line:
    ldh a, [$ff44]
    cp 144
    jr c, wait_line
    ret
"""


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


class Audio(C.Structure):
    _fields_ = [("samples", C.POINTER(C.c_int16)), ("frames", C.c_size_t), ("sampleRate", C.c_double)]


def make_rom(work, player, cgb):
    source = work / f"seat-{player + 1}-{'color' if cgb else 'mono'}.asm"
    obj = source.with_suffix(".o")
    rom = source.with_suffix(".gbc" if cgb else ".gb")
    source.write_text(ASM.format(
        seed=SEEDS[player], clock_marker=RTC_MARKER,
        seconds=RTC_SECONDS[player], minutes=RTC_MINUTES[player],
        keys=3 ^ (1 << player), sending=WORDS[player], receiving=WORDS[1 - player],
        control=0x81 if player == 0 else 0x80, cgb=int(cgb),
        color_low=(31, 0)[player], color_high=(0, 124)[player],
        shade=(3, 2)[player], pan=(0x10, 1)[player], pitch=(107, 36)[player],
    ))
    subprocess.run([RGBDS / "rgbasm", "-o", obj, source], check=True)
    subprocess.run([RGBDS / "rgblink", "-o", rom, obj], check=True)
    fix = [RGBDS / "rgbfix", "-v", "-p", "0", "-t", f"LINK SEAT {player + 1}",
           "-m", "0x10", "-r", "2"]  # MBC3 with 8 KiB battery RAM and RTC
    if cgb:
        fix.append("-C")
    subprocess.run([*fix, rom], check=True)
    return rom


def make_bridge(work):
    source = ROOT / "Sources" / "RetroBridge"
    library = work / "bridge.dylib"
    subprocess.run(
        ["xcrun", "clang", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
         "-I", source / "include", source / "RetroBridge.c", "-o", library], check=True,
    )
    bridge = C.CDLL(str(library))
    ptr = C.c_void_p
    for name, args, result in (
        ("rb_create_with_gb_link", [C.c_char_p] * 5 + [ptr, C.c_size_t], ptr),
        ("rb_create", [C.c_char_p] * 4 + [ptr, C.c_size_t], ptr),
        ("rb_destroy", [ptr], None),
        ("rb_memory_size", [ptr, C.c_uint], C.c_size_t),
        ("rb_read_memory", [ptr, C.c_uint, ptr, C.c_size_t], C.c_bool),
        ("rb_write_memory", [ptr, C.c_uint, ptr, C.c_size_t], C.c_bool),
        ("rb_set_input", [ptr, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
        ("rb_set_second_input", [ptr, C.c_uint16], None),
        ("rb_snapshots_supported", [ptr], C.c_bool),
        ("rb_run", [ptr], C.c_bool),
        ("rb_frame", [ptr], Frame),
        ("rb_audio", [ptr], Audio),
    ):
        function = getattr(bridge, name)
        function.argtypes = args
        function.restype = result
    return bridge


def start(function, core, roms, work, error):
    return function(*(os.fsencode(path) for path in (core, *roms, work, work)), error, len(error))


def read_memory(bridge, session, memory_id):
    size = bridge.rb_memory_size(session, memory_id)
    assert size > 0, memory_id
    data = (C.c_ubyte * size)()
    assert bridge.rb_read_memory(session, memory_id, data, size)
    return data


def stock_sram(bridge, core, roms, work, error):
    saves = []
    for rom, seed in zip(roms, SEEDS):
        session = start(bridge.rb_create, core, [rom], work, error)
        assert session, error.value.decode()
        try:
            assert bridge.rb_memory_size(session, 1) == 48
            memory = read_memory(bridge, session, 0)
            assert len(memory) == 8192
            memory[0] = seed
            memory[1] = 0xFF
            memory[2] = 0xFF
            memory[3] = seed ^ 0xFF
            assert bridge.rb_write_memory(session, 0, memory, len(memory))
            saves.append(read_memory(bridge, session, 0))
        finally:
            bridge.rb_destroy(session)
    return saves


def color_marks(frame):
    assert (frame.width, frame.height) == (320, 144), (frame.width, frame.height)
    return tuple(C.string_at(frame.pixels + 72 * frame.stride + 4 * x, 4) for x in (80, 240))


def has_exchange(bridge, session):
    return all(read_memory(bridge, session, memory_id)[1] == word
               for memory_id, word in zip(SAVE_IDS, reversed(WORDS)))


def verify(bridge, core, stock_core, roms, work):
    error = C.create_string_buffer(1024)
    saves = stock_sram(bridge, stock_core, roms, work, error)
    clocks = None

    for attempt in range(2):
        session = start(bridge.rb_create_with_gb_link, core, roms, work, error)
        assert session, error.value.decode()
        try:
            assert not bridge.rb_snapshots_supported(session)
            for memory_id, battery in zip(SAVE_IDS, saves):
                assert bridge.rb_write_memory(session, memory_id, battery, len(battery))
            if clocks:
                for memory_id, clock in zip(RTC_IDS, clocks):
                    assert bridge.rb_write_memory(session, memory_id, clock, len(clock))

            bridge.rb_set_input(session, JOYPAD_A, 0, 0, False)
            for _ in range(180):
                assert bridge.rb_run(session)
            before = color_marks(bridge.rb_frame(session))
            assert not has_exchange(bridge, session), "Player two must receive its own joypad input"

            bridge.rb_set_second_input(session, JOYPAD_B)
            for _ in range(120):
                assert bridge.rb_run(session)
                if has_exchange(bridge, session):
                    break
            assert has_exchange(bridge, session), "Both cartridges must receive the other cartridge's byte"
            peaks = [0, 0]
            for _ in range(12):
                assert bridge.rb_run(session)
                audio = bridge.rb_audio(session)
                assert audio.sampleRate == 48000
                for channel in range(2):
                    peak = max((abs(audio.samples[2 * i + channel]) for i in range(audio.frames)), default=0)
                    peaks[channel] = max(peaks[channel], peak)
            after = color_marks(bridge.rb_frame(session))
            assert all(a != b for a, b in zip(before, after)) and after[0] != after[1], (before, after)
            assert min(peaks) > 256, peaks

            saves = [read_memory(bridge, session, memory_id) for memory_id in SAVE_IDS]
            clocks = [read_memory(bridge, session, memory_id) for memory_id in RTC_IDS]
            assert bytes(clocks[0]) != bytes(clocks[1])
            assert all(len(clock) == 32 for clock in clocks), [len(clock) for clock in clocks]
            for battery, seed, word in zip(saves, SEEDS, reversed(WORDS)):
                assert tuple(battery[:4]) == (seed, word, RTC_MARKER, seed ^ 0xFF)
                battery[1] = 0xFF
        finally:
            bridge.rb_destroy(session)


if __name__ == "__main__":
    core = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else CORES / "sameboy_libretro.dylib"
    with tempfile.TemporaryDirectory(prefix="handheld-gb-link-") as directory:
        work = Path(directory)
        bridge = make_bridge(work)
        cartridges = {(player, cgb): make_rom(work, player, cgb)
                      for player in range(2) for cgb in (False, True)}
        invalid = work / "incomplete.gb"
        invalid.write_bytes(bytes(64))
        error = C.create_string_buffer(1024)
        assert not start(bridge.rb_create_with_gb_link, core, [cartridges[0, False], invalid], work, error)
        assert b"complete ROM header" in error.value
        for p1, p2 in ((False, True), (True, False), (False, False), (True, True)):
            verify(bridge, core, CORES / "mgba_libretro.dylib",
                   [cartridges[0, p1], cartridges[1, p2]], work)
            print(f"{'GBC' if p1 else 'GB'} ↔ {'GBC' if p2 else 'GB'} link verified "
                  "(independent joypads, both serial bytes, mGBA SRAM import, "
                  "native RTC cold restore, dual screens, and mixed stereo audio).")

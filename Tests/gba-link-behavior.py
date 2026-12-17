#!/usr/bin/env python3
"""Verify two original GBA diagnostic ROMs exchange two independent values over a link cable."""

import ctypes as C
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SAVE_IDS = (0, 3)
JOYPAD_A = 1 << 8
JOYPAD_B = 1 << 0
WORDS = (0x2457, 0x96A3)
SEEDS = (0x35, 0xC6)
RESULTS = (0x19, 0x84)
SCREEN_MARKS = (bytes((0, 251, 0, 255)), bytes((255, 0, 255, 255)))
ARM = """
.syntax unified
.arm
.section .text
    ldr r0, =0x04000000       @ display status
    mov r1, #0
    strh r1, [r0]             @ backdrop only
    ldr r8, =0x05000000
    mov r1, #0x1f
    strh r1, [r8]             @ red until the diagnostic passes
    ldr r6, =0x0e000000
    ldrb r1, [r6]
    cmp r1, #{seed}
    bne fail                  @ each cartridge must receive its own battery data
    ldr r5, =0x04000130       @ independent host controller inputs
wait_keys:
    ldrh r1, [r5]
    and r1, r1, #3
    cmp r1, #{keys}
    bne wait_keys
    ldr r4, =0x04000120
    mov r1, #0
    strh r1, [r4, #0x14]      @ RCNT: serial mode
    ldr r1, =0x2003
    strh r1, [r4, #8]         @ SIOCNT: multiplayer at 115200
    ldr r1, ={sending}
    strh r1, [r4, #10]        @ SIOMLT_SEND is distinct for the two cartridges
    mov r2, #8
vblank_end:
    ldrh r1, [r0, #4]
    tst r1, #1
    bne vblank_end
vblank_start:
    ldrh r1, [r0, #4]
    tst r1, #1
    beq vblank_start
    subs r2, r2, #1
    bne vblank_end
    ldr r2, ={first}
    ldr r3, ={second}
check:
    ldrh r1, [r4, #8]         @ wait for a ready cable without a transfer in progress
    and r5, r1, #0x8c
    cmp r5, #{status}
    bne check
    ldrh r5, [r4]            @ compare both received words, including the peer's
    cmp r5, r2
    bne retry
    ldrh r5, [r4, #2]
    cmp r5, r3
    bne retry
    mov r1, #{result}
    strb r1, [r6, #1]
    ldr r1, ={color}
    strh r1, [r8]
fail:
    b fail
retry:
    tst r1, #4               @ only the parent console can clock a transfer
    orreq r1, r1, #0x80
    strheq r1, [r4, #8]
    b check
.ltorg
"""


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


class Audio(C.Structure):
    _fields_ = [("samples", C.c_void_p), ("frames", C.c_size_t), ("sampleRate", C.c_double)]


def make_rom(work, player):
    source = work / f"link-seat-{player + 1}.s"
    obj = source.with_suffix(".o")
    source.write_text(ARM.format(
        seed=SEEDS[player], sending=WORDS[player], first=WORDS[0], second=WORDS[1],
        keys=3 ^ (1 << player), status=8 + 4 * player, result=RESULTS[player],
        color=(0x03e0, 0x7c1f)[player],
    ))
    subprocess.run(
        ["xcrun", "clang", "-target", "arm-none-eabi", "-mcpu=arm7tdmi",
         "-c", source, "-o", obj], check=True,
    )
    dump = subprocess.check_output(
        ["xcrun", "llvm-objdump", "-s", "-j", ".text", obj], text=True,
    )
    code = bytearray()
    for line in dump.splitlines():
        words = line.split()
        if words and re.fullmatch(r"[0-9a-f]{4,8}", words[0]):
            for word in words[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", word):
                    break
                code.extend(bytes.fromhex(word))
    if not 32 <= len(code) <= 512:
        raise AssertionError(f"Unexpected ARM payload length {len(code)}")
    rom = bytearray(0x2000)
    struct.pack_into("<I", rom, 0, 0xEA00002E)  # ARM branch to offset 0xc0
    rom[0xA0:0xAC] = f"CABLE SEAT {player + 1}".encode()
    rom[0xAC:0xB2] = f"CBL{player + 1}00".encode()
    rom[0xB2] = 0x96
    rom[0xBD] = (-0x19 - sum(rom[0xA0:0xBD])) & 0xFF
    rom[0xC0:0xC0 + len(code)] = code
    rom[0x1000:0x1009] = b"SRAM_V113"
    path = source.with_suffix(".gba")
    path.write_bytes(rom)
    return path


def make_bridge(work):
    source = ROOT / "Sources" / "RetroBridge"
    library = work / "bridge.dylib"
    subprocess.run(
        ["xcrun", "clang", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
         "-I", source / "include", source / "RetroBridge.c", "-o", library], check=True,
    )
    bridge = C.CDLL(str(library))
    pointer = C.c_void_p
    for name, argtypes, result in (
        ("rb_create_with_gba_link", [C.c_char_p] * 5 + [pointer, C.c_size_t], pointer),
        ("rb_destroy", [pointer], None),
        ("rb_memory_size", [pointer, C.c_uint], C.c_size_t),
        ("rb_read_memory", [pointer, C.c_uint, pointer, C.c_size_t], C.c_bool),
        ("rb_write_memory", [pointer, C.c_uint, pointer, C.c_size_t], C.c_bool),
        ("rb_set_input", [pointer, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
        ("rb_set_second_input", [pointer, C.c_uint16], None),
        ("rb_snapshots_supported", [pointer], C.c_bool),
        ("rb_cheats_supported", [pointer], C.c_bool),
        ("rb_reset", [pointer], None),
        ("rb_run", [pointer], C.c_bool),
        ("rb_frame", [pointer], Frame),
        ("rb_audio", [pointer], Audio),
    ):
        function = getattr(bridge, name)
        function.argtypes = argtypes
        function.restype = result
    return bridge


def start(bridge, core, roms, work, error):
    return bridge.rb_create_with_gba_link(
        *(os.fsencode(path) for path in (core, *roms, work, work)), error, len(error),
    )


def color_marks(frame):
    assert (frame.width, frame.height) == (480, 160), (frame.width, frame.height)
    return tuple(C.string_at(frame.pixels + 80 * frame.stride + 4 * x, 4) for x in (120, 360))


def verify(bridge, core, roms, work):
    error = C.create_string_buffer(1024)
    invalid = work / "invalid.gba"
    invalid.write_bytes(bytes(256))
    assert not start(bridge, core, [roms[0], invalid], work, error), error.value
    assert error.value

    session = start(bridge, core, roms, work, error)
    assert session, error.value.decode()
    try:
        assert not bridge.rb_snapshots_supported(session)
        assert not bridge.rb_cheats_supported(session)
        assert all(bridge.rb_memory_size(session, memory_id) == 0 for memory_id in (1, 4))
        buffers = []
        for memory_id, seed in zip(SAVE_IDS, SEEDS):
            size = bridge.rb_memory_size(session, memory_id)
            assert size == 131072, size
            battery = (C.c_ubyte * size)()
            C.memset(battery, 255, size)
            battery[0] = seed
            assert bridge.rb_write_memory(session, memory_id, battery, size)
            buffers.append(battery)

        for attempt in range(2):
            bridge.rb_set_input(session, JOYPAD_A, 0, 0, False)
            bridge.rb_set_second_input(session, 0)
            for _ in range(20):
                assert bridge.rb_run(session)
            assert color_marks(bridge.rb_frame(session)) != SCREEN_MARKS
            bridge.rb_set_second_input(session, JOYPAD_B)
            for frame_number in range(1, 121):
                assert bridge.rb_run(session)
                marks = color_marks(bridge.rb_frame(session))
                if marks == SCREEN_MARKS:
                    break
            assert marks == SCREEN_MARKS, marks
            audio = bridge.rb_audio(session)
            assert audio.samples and audio.frames > 0 and audio.sampleRate == 32768
            for memory_id, battery, seed, result in zip(SAVE_IDS, buffers, SEEDS, RESULTS):
                assert bridge.rb_read_memory(session, memory_id, battery, len(battery))
                assert (battery[0], battery[1]) == (seed, result), bytes(battery[:2])
                battery[1] = 255
                assert bridge.rb_write_memory(session, memory_id, battery, len(battery))
            if not attempt:
                bridge.rb_reset(session)
        print(f"GBA link verified through RetroBridge before and after reset "
              f"(both players received 0x{WORDS[0]:04x} and 0x{WORDS[1]:04x}; "
              "separate joypads, battery saves, RGB video, and stereo audio verified).")
    finally:
        bridge.rb_destroy(session)


if __name__ == "__main__":
    core = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else (
        ROOT / "Cores" / os.uname().machine / "mgba_splitscreen_libretro.dylib"
    )
    with tempfile.TemporaryDirectory(prefix="handheld-gba-link-") as temporary:
        work = Path(temporary)
        verify(make_bridge(work), core, [make_rom(work, player) for player in range(2)], work)

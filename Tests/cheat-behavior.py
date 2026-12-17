#!/usr/bin/env python3
"""Apply and remove real codes against original handheld diagnostic cartridges."""

import ctypes as C
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
JOYPAD_A = 1 << 8
DS_ADDRESS = 0x023F0000

GBA_PROBE = """
    ldr r0, =0x04000130
    ldr r1, =0x0203f000
    ldr r2, =0x0e000000
    ldr r4, =0x08000300
    mov r3, #0
    strh r3, [r1]
probe:
    ldrh r3, [r0]
    tst r3, #1
    moveq r3, #0
    strheq r3, [r1]
    ldrb r3, [r1]
    strb r3, [r2]
    ldrb r3, [r1, #1]
    strb r3, [r2, #1]
    ldrb r3, [r4]
    strb r3, [r2, #2]
    b probe
"""

DS_PROBE = """
    ldr r0, =0x04000130
    ldr r1, =0x023f0000
    mov r2, #0
    str r2, [r1]
    str r2, [r1, #4]
probe:
    ldrh r3, [r0]
    tst r3, #1
    streq r2, [r1]
    streq r2, [r1, #4]
    b probe
"""

DS_ARM7 = """
    ldr r0, =0x0380fffc      @ ARM7 BIOS IRQ handler pointer
    adr r1, acknowledge_vblank
    str r1, [r0]
    ldr r0, =0x04000004
    mov r1, #8
    strh r1, [r0]            @ DISPSTAT VBlank IRQ enable
    ldr r0, =0x04000208
    mov r1, #1
    str r1, [r0, #8]         @ IE VBlank enable
    str r1, [r0]             @ IME master enable
    mrs r1, cpsr
    bic r1, r1, #0x80
    msr cpsr_c, r1
idle:
    b idle
acknowledge_vblank:
    ldr r0, =0x04000214
    mov r1, #1
    str r1, [r0]             @ IF acknowledges the interrupt
    bx lr
"""


def assemble(work, name, cpu, program):
    source = work / f"{name}.s"
    obj = source.with_suffix(".o")
    source.write_text(".syntax unified\n.arm\n.section .text\n" + program + "\n.ltorg\n")
    subprocess.run(["xcrun", "clang", "-target", "arm-none-eabi", f"-mcpu={cpu}",
                    "-c", source, "-o", obj], check=True)
    dump = subprocess.check_output(["xcrun", "llvm-objdump", "-s", "-j", ".text", obj], text=True)
    code = bytearray()
    for line in dump.splitlines():
        parts = line.split()
        if parts and re.fullmatch(r"[0-9a-f]{4,8}", parts[0]):
            for part in parts[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", part):
                    break
                code.extend(bytes.fromhex(part))
    assert 32 <= len(code) <= 512, len(code)
    return code


def make_gb(work, cgb):
    rom = bytearray(0x8000)
    rom[0x100:0x104] = bytes.fromhex("00 C3 50 01")  # nop; jp $0150
    rom[0x104:0x108] = bytes.fromhex("CE ED 66 66")  # mGBA's four-byte cartridge header signature.
    rom[0x134:0x13F] = b"CHEAT PROBE"
    rom[0x143] = 0x80 if cgb else 0
    rom[0x147] = 0x03  # MBC1 with battery SRAM.
    rom[0x149] = 0x02  # 8 KiB of SRAM.
    rom[0x14D] = (-sum(rom[0x134:0x14D]) - 25) & 0xFF
    setup = bytes.fromhex("3E 0A EA 00 00 3E 10 E0 00 AF EA 00 C1 EA 01 C1")
    controls = bytes.fromhex("F0 00 CB 47 20 07 AF EA 00 C1 EA 01 C1")  # A clears both RAM targets.
    results = bytes.fromhex("FA 00 C1 EA 00 A0 FA 01 C1 EA 01 A0 FA 00 03 EA 02 A0")
    loop = controls + results + bytes((0x18, (-len(controls) - len(results) - 2) & 0xFF))
    program = setup + loop  # Copy the working-RAM and ROM observations into cartridge SRAM.
    rom[0x150:0x150 + len(program)] = program
    path = work / ("cheat-probe.gbc" if cgb else "cheat-probe.gb")
    path.write_bytes(rom)
    return path


def make_gba(work):
    code = assemble(work, "cheat-gba", "arm7tdmi", GBA_PROBE)
    rom = bytearray(0x2000)
    struct.pack_into("<I", rom, 0, 0xEA00002E)
    rom[0xA0:0xAC] = b"CHEAT PROBE "
    rom[0xAC:0xB2] = b"CHT100"
    rom[0xB2] = 0x96
    rom[0xBD] = (-0x19 - sum(rom[0xA0:0xBD])) & 0xFF
    rom[0xC0:0xC0 + len(code)] = code
    rom[0x1000:0x1009] = b"SRAM_V113"
    path = work / "cheat-probe.gba"
    path.write_bytes(rom)
    return path


def crc16(data):
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def make_ds(work):
    code = assemble(work, "cheat-ds", "arm946e-s", DS_PROBE)
    arm7 = assemble(work, "cheat-ds-arm7", "arm7tdmi", DS_ARM7)
    rom = bytearray(0x20000)
    rom[0:11] = b"CHEAT PROBE"
    rom[0x0C:0x12] = b"####00"  # Standard homebrew marker instead of a retail logo.
    # The NDS boot process replaces the first 0x800 bytes of the ARM9 secure-area window.
    struct.pack_into("<8I", rom, 0x20, 0x4000, 0x02004800, 0x02004000, 0x800 + len(code),
                     0x8000, 0x02380000, 0x02380000, len(arm7))
    struct.pack_into("<2I", rom, 0x80, len(rom), 0x4000)
    struct.pack_into("<H", rom, 0x15C, crc16(rom[0xC0:0x15C]))
    struct.pack_into("<H", rom, 0x15E, crc16(rom[:0x15E]))
    rom[0x4800:0x4800 + len(code)] = code
    rom[0x8000:0x8000 + len(arm7)] = arm7
    path = work / "cheat-probe.nds"
    path.write_bytes(rom)
    return path


def make_bridge(work):
    source = ROOT / "Sources" / "RetroBridge"
    library = work / "bridge.dylib"
    subprocess.run(["xcrun", "clang", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-I", source / "include", source / "RetroBridge.c", "-o", library], check=True)
    bridge = C.CDLL(str(library))
    pointer = C.c_void_p
    for name, args, result in (
        ("rb_create", [C.c_char_p] * 4 + [pointer, C.c_size_t], pointer),
        ("rb_destroy", [pointer], None),
        ("rb_error", [pointer], C.c_char_p),
        ("rb_run", [pointer], C.c_bool),
        ("rb_set_input", [pointer, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
        ("rb_memory_size", [pointer, C.c_uint], C.c_size_t),
        ("rb_read_memory", [pointer, C.c_uint, pointer, C.c_size_t], C.c_bool),
        ("rb_cheats_supported", [pointer], C.c_bool),
        ("rb_cheat_code_is_valid", [pointer, C.c_char_p], C.c_bool),
        ("rb_clear_cheats", [pointer], C.c_bool),
        ("rb_set_cheat", [pointer, C.c_uint, C.c_bool, C.c_char_p], C.c_bool),
    ):
        function = getattr(bridge, name)
        function.argtypes = args
        function.restype = result
    return bridge


def run_frames(bridge, session, frames=8, buttons=0):
    bridge.rb_set_input(session, buttons, 0, 0, False)
    for _ in range(frames):
        assert bridge.rb_run(session), bridge.rb_error(session).decode()


def verify_stock(bridge, core, rom, work):
    error = C.create_string_buffer(1024)
    session = bridge.rb_create(*(os.fsencode(path) for path in (core, rom, work, work)), error, len(error))
    assert session, error.value.decode()
    try:
        assert not bridge.rb_cheats_supported(session)
        assert not bridge.rb_cheat_code_is_valid(session, b"A53-00F")
        assert not bridge.rb_clear_cheats(session)
        assert not bridge.rb_set_cheat(session, 0, True, b"A53-00F")
        run_frames(bridge, session)
    finally:
        bridge.rb_destroy(session)


def verify(bridge, core, rom, work, code, bad_code, memory_id, offset, expected):
    error = C.create_string_buffer(1024)
    session = bridge.rb_create(*(os.fsencode(path) for path in (core, rom, work, work)), error, len(error))
    assert session, error.value.decode()
    try:
        assert bridge.rb_cheats_supported(session), core.name
        assert bridge.rb_cheat_code_is_valid(session, code), code
        assert not bridge.rb_cheat_code_is_valid(session, bad_code), bad_code
        assert not bridge.rb_cheat_code_is_valid(session, b"+\r\n\t")
        assert not bridge.rb_cheat_code_is_valid(session, b" " * 4097)

        run_frames(bridge, session, 20)
        size = bridge.rb_memory_size(session, memory_id)
        assert size >= offset + len(expected), (memory_id, size)
        buffer = C.create_string_buffer(size)

        def observed():
            assert bridge.rb_read_memory(session, memory_id, buffer, size)
            return C.string_at(C.addressof(buffer) + offset, len(expected))

        zeroes = bytes(len(expected))
        assert observed() == zeroes, observed().hex()
        assert bridge.rb_set_cheat(session, 0, True, code)
        run_frames(bridge, session)
        assert observed() == expected, (observed().hex(), expected.hex())

        # Pressing A clears the guest RAM, but the active cheat restores it after release.
        assert not bridge.rb_set_cheat(session, 0, True, bad_code)
        run_frames(bridge, session, buttons=JOYPAD_A)
        run_frames(bridge, session)
        assert observed() == expected, observed().hex()

        assert bridge.rb_clear_cheats(session)
        run_frames(bridge, session, buttons=JOYPAD_A)
        run_frames(bridge, session)
        assert observed() == zeroes, observed().hex()
    finally:
        bridge.rb_destroy(session)


def main():
    cores = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "Cores" / os.uname().machine
    mgba = cores / "mgba_cheats_libretro.dylib"
    if not mgba.is_file():
        raise SystemExit("Build the mGBA cheat core with ./Scripts/build-mgba-cheats.sh and rerun.")
    with tempfile.TemporaryDirectory(prefix="handheld-cheats-") as temporary:
        work = Path(temporary)
        bridge = make_bridge(work)
        for cgb in (False, True):
            verify(bridge, mgba, make_gb(work, cgb), work,
                   b"01A500C1\n016D01C1\nA53-00F", b"01A500C1+GGG-123", 0, 0, b"\xA5\x6D\xA5")
            print(f"PASS mGBA GameShark and Game Genie on {'GBC' if cgb else 'GB'}")
        gba = make_gba(work)
        stock = cores / "mgba_libretro.dylib"
        if stock.is_file():
            verify_stock(bridge, stock, gba, work)
            print("PASS stock mGBA still boots without advertising the cheat editor")
        verify(bridge, mgba, gba, work,
               b"3203F000 00A5\r\n3203F001\t006D", b"3203F000 00A", 0, 0, b"\xA5\x6D")
        print("PASS mGBA CodeBreaker writes both GBA bytes and clears the active code")
        verify(bridge, mgba, gba, work,
               b"60000180 000000B7", b"60000180 0000Z0B7", 0, 0, b"\0\0\xB7")
        print("PASS mGBA GameShark ROM patch restores the original GBA bytes on clear")
        verify(bridge, cores / "melondsds_libretro.dylib", make_ds(work), work,
               b"023F0000+6D35A5C6\r\n023F000412345678", b"023F0000 00A5", 2,
               DS_ADDRESS - 0x02000000, struct.pack("<II", 0x6D35A5C6, 0x12345678))
        print("PASS melonDS DS Action Replay writes both ARM9 words and clears the active code")


if __name__ == "__main__":
    main()

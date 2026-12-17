#!/usr/bin/env python3
"""Exercise the GBA Pokémon cartridge hardware profiles with an original diagnostic."""

import argparse
import ctypes as C
from datetime import date, datetime, timedelta
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
SAVE_RAM = 0
FLASH_BANK = 64 * 1024
ROM_SIZE = 0x2000
ROM_CODE_OFFSET = 0x200
ADDRESS = 0x0123
VALUES = (0x2A, 0x73)
PROFILES = {"AXVJ": True, "AXPJ": True, "BPEJ": True, "BPRJ": False, "BPGJ": False}
RTC_TIME_ZONES = ("Asia/Shanghai", "America/Los_Angeles")

ARM = """
.syntax unified
.arm
.section .text
    ldr r0, =0x04000000
    ldr r1, =0x0403
    strh r1, [r0]              @ Mode 3, BG2 enabled
    ldr r9, =0x06000000
    mov r1, #31
    strh r1, [r9]              @ red until all Flash checks pass
    ldr r4, =0x0e000000
    ldr r5, =0x0e000123
    ldr r6, =0x0e005555
    ldr r7, =0x0e002aaa
    ldr r0, =0x04000004
    mov r8, #3
vblank_end:
    ldrh r1, [r0]
    tst r1, #1
    bne vblank_end
vblank_start:
    ldrh r1, [r0]
    tst r1, #1
    beq vblank_start
    subs r8, r8, #1
    bne vblank_end
    ldr r0, =0x04000130
    ldrh r8, [r0]
    and r8, r8, #1            @ A held programs, no button only reads
    mov r10, #0
    mov r11, #0x2a
    adr lr, bank_zero_done
    b bank
bank_zero_done:
    mov r10, #1
    mov r11, #0x73
    adr lr, bank_one_done
    b bank
bank_one_done:
    ldr r1, =0x03e0
    strh r1, [r9]              @ green

    ldr r4, =0x080000c4        @ cartridge GPIO data/direction/control
    mov r0, #1
    strh r0, [r4, #4]         @ enable readable GPIO
    mov r0, #7
    strh r0, [r4, #2]
    mov r0, #1
    strh r0, [r4]             @ CS low, then begin the RTC transaction
    mov r0, #5
    strh r0, [r4]
    mov r0, #0xa6            @ RTC read date/time, LSB first
    mov r2, #8
send_bit:
    and r1, r0, #1
    orr r1, r1, #2
    mov r1, r1, lsl #1
    strh r1, [r4]
    orr r1, r1, #1
    strh r1, [r4]
    mov r0, r0, lsr #1
    subs r2, r2, #1
    bne send_bit
    mov r1, #5
    strh r1, [r4, #2]         @ release SIO, keep SCK/CS as outputs
    mov r3, #2
read_byte:
    mov r0, #0
    mov r2, #0
read_bit:
    mov r1, #4
    strh r1, [r4]
    ldrh r1, [r4]
    and r1, r1, #2
    mov r1, r1, lsr #1
    orr r0, r0, r1, lsl r2
    mov r1, #5
    strh r1, [r4]
    add r2, r2, #1
    cmp r2, #8
    bne read_bit
    and r1, r0, #15           @ display low BCD nibble in red
    and r2, r0, #240          @ display high BCD nibble in green
    orr r1, r1, r2, lsl #1
    strh r1, [r9, r3]
    add r3, r3, #2
    cmp r3, #16
    bne read_byte
    mov r0, #1
    strh r0, [r4]
finished:
    b finished

bank:
    mov r12, lr
    mov r0, #0xb0
    adr lr, switch_bank
    b flash_command
switch_bank:
    strb r10, [r4]
    cmp r8, #0
    bne poll
    ldrb r0, [r5]
    cmp r0, #255
    bne finished              @ a fresh flash should be erased
    mov r0, #0xa0
    adr lr, program_byte
    b flash_command
program_byte:
    strb r11, [r5]
poll:
    ldrb r0, [r5]
    cmp r0, r11
    bne poll
    bx r12

flash_command:
    mov r1, #0xaa
    strb r1, [r6]
    mov r1, #0x55
    strb r1, [r7]
    strb r0, [r6]
    bx lr
.ltorg
"""


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def assemble(work, assembly=ARM):
    source = work / "flash-probe.s"
    obj = source.with_suffix(".o")
    source.write_text(assembly)
    subprocess.run(["xcrun", "clang", "-target", "arm-none-eabi", "-mcpu=arm7tdmi",
                    "-c", source, "-o", obj], check=True)
    dump = subprocess.check_output(["xcrun", "llvm-objdump", "-s", "-j", ".text", obj], text=True)
    code = bytearray()
    for line in dump.splitlines():
        if re.match(r"^\s+[0-9a-f]{4,8} ", line):
            for word in line.split()[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", word):
                    break
                code.extend(bytes.fromhex(word))
    assert code and len(code) <= ROM_SIZE - ROM_CODE_OFFSET
    return code


def make_rom(path, code, profile):
    rom = bytearray(ROM_SIZE)
    struct.pack_into("<I", rom, 0, 0xEA00007E)  # branch to 0x200, beyond the GPIO registers
    rom[0xA0:0xAC] = b"FLASH PROBE "
    rom[0xAC:0xB2] = profile.encode() + b"00"
    rom[0xB2] = 0x96
    rom[0xBD] = (-0x19 - sum(rom[0xA0:0xBD])) & 0xFF
    rom[ROM_CODE_OFFSET:ROM_CODE_OFFSET + len(code)] = code
    path.write_bytes(rom)


def bridge_at(work):
    source = ROOT / "Sources" / "RetroBridge"
    library = work / "bridge.dylib"
    subprocess.run(["xcrun", "clang", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-I", source / "include", source / "RetroBridge.c", "-o", library], check=True)
    bridge = C.CDLL(str(library))
    pointer = C.c_void_p
    memory = [pointer, C.c_uint, pointer, C.c_size_t]
    for name, args, result in (
        ("create", [C.c_char_p] * 4 + [pointer, C.c_size_t], pointer),
        ("destroy", [pointer], None),
        ("memory_size", [pointer, C.c_uint], C.c_size_t),
        ("read_memory", memory, C.c_bool),
        ("write_memory", memory, C.c_bool),
        ("set_input", [pointer, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
        ("run", [pointer], C.c_bool),
        ("frame", [pointer], Frame),
    ):
        function = getattr(bridge, f"rb_{name}")
        function.argtypes, function.restype = args, result
    return bridge


def run(bridge, core, rom, save, work, has_clock, program, check_local_rtc):
    error = C.create_string_buffer(1024)
    session = bridge.rb_create(os.fsencode(core), os.fsencode(rom), os.fsencode(work), os.fsencode(work),
                               error, len(error))
    assert session, error.value.decode(errors="replace")
    try:
        assert bridge.rb_memory_size(session, SAVE_RAM) == 2 * FLASH_BANK
        if program:
            bridge.rb_set_input(session, 1 << 8, 0, 0, False)
        else:
            previous = save.read_bytes()
            assert bridge.rb_write_memory(session, SAVE_RAM, previous, len(previous))
        before = int(time.time())
        for _ in range(15):
            assert bridge.rb_run(session)
        after = int(time.time())
        result = C.create_string_buffer(2 * FLASH_BANK)
        assert bridge.rb_read_memory(session, SAVE_RAM, result, len(result))
        values = tuple(result.raw[offset + ADDRESS] for offset in (0, FLASH_BANK))
        frame = bridge.rb_frame(session)
        assert (frame.width, frame.height) == (240, 160)
        pixels = C.string_at(frame.pixels, 32)
        assert values == VALUES, (f"{rom.name}: program={program}, expected Flash bytes {VALUES}, read {values}; "
                                  f"pixels {pixels.hex()}")
        if program:
            assert result.raw.count(b"\xff") == 2 * FLASH_BANK - len(VALUES), "unexpected guest writes"
            save.write_bytes(result.raw)
        else:
            assert result.raw == previous, "read-only guest changed the imported Flash image"
        assert pixels[1] > 200 and pixels[0] < 40 and pixels[2] < 40, "guest could not read both banks"
        bcd = tuple((pixels[offset + 1] >> 3) * 10 + (pixels[offset] >> 3) for offset in range(4, 32, 4))
        if not has_clock:
            assert bcd == (0,) * 7, f"unexpected calendar GPIO data for {rom.name}: {bcd}"
        elif check_local_rtc:
            expected = set()
            for timestamp in range(before - 2, after + 3):
                stamp = datetime.fromtimestamp(timestamp)
                weekday = (stamp.weekday() + 1) % 7  # This RTC uses Sunday as day 0.
                for hour in (stamp.hour, stamp.hour % 12):
                    expected.add((stamp.year % 100, stamp.month, stamp.day, weekday,
                                  hour, stamp.minute, stamp.second))
            assert bcd in expected, f"{rom.name}: RTC does not follow {os.environ['TZ']}: {bcd}"
        else:
            today = date.today()
            dates = {(day.year % 100, day.month, day.day)
                     for day in (today - timedelta(days=1), today, today + timedelta(days=1))}
            assert bcd[:3] in dates, f"invalid date from cartridge GPIO: {bcd}"
    finally:
        bridge.rb_destroy(session)


def run_profiles(core, check_local_rtc=False):
    core = core.resolve()
    assert core.is_file(), core
    clock = (" with local time over GPIO before and after reopen" if check_local_rtc
             else " with calendar read over GPIO")
    with tempfile.TemporaryDirectory(prefix="handheld-gba-flash-") as temporary:
        work = Path(temporary)
        bridge = bridge_at(work)
        code = assemble(work)
        for profile, has_clock in PROFILES.items():
            rom = work / f"{profile}-diagnostic.gba"
            save = rom.with_suffix(".sav")
            make_rom(rom, code, profile)
            run(bridge, core, rom, save, work, has_clock, program=True, check_local_rtc=check_local_rtc)
            run(bridge, core, rom, save, work, has_clock, program=False, check_local_rtc=check_local_rtc)
            print(f"PASS {profile} 128 KiB Flash bank programming and cold import"
                  + (clock if has_clock else ""))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check-local-rtc", action="store_true",
                        help="verify all RTC fields in two process-local time zones using the packaged core")
    parser.add_argument("--core", type=Path, help="override the mGBA core path")
    parser.add_argument("--build-rtc-probe", type=Path,
                        help="write the original RTC write probe for each clocked cartridge profile")
    parser.add_argument("--build-link-rtc-probe", type=Path,
                        help="write two original probes that exchange clock readings over linked GBA cartridges")
    arguments = parser.parse_args()
    if arguments.build_link_rtc_probe is not None:
        directory = arguments.build_link_rtc_probe
        directory.mkdir(parents=True, exist_ok=True)
        assembly = Path(__file__).with_name("gba-rtc-guest.s").read_text()
        with tempfile.TemporaryDirectory(prefix="handheld-gba-link-rtc-build-") as temporary:
            for player, profile in enumerate(("AXVJ", "BPEJ")):
                code = assemble(Path(temporary), f".equ LINK_RTC_SIDE, {player}\n" + assembly)
                make_rom(directory / f"{profile}-rtc-link.gba", code, profile)
        return
    if arguments.build_rtc_probe is not None:
        directory = arguments.build_rtc_probe
        directory.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix="handheld-gba-rtc-build-") as temporary:
            assembly = Path(__file__).with_name("gba-rtc-guest.s").read_text()
            code = assemble(Path(temporary), assembly)
        for profile, has_clock in PROFILES.items():
            if has_clock:
                make_rom(directory / f"{profile}-rtc.gba", code, profile)
        return
    architecture = os.uname().machine
    if not arguments.check_local_rtc:
        run_profiles(arguments.core or ROOT / "Cores" / architecture / "mgba_libretro.dylib")
        return

    core = arguments.core or (ROOT / "dist" / "Handheld Studio.app" / "Contents" / "Resources" / "Cores"
                              / architecture / "mgba_cheats_libretro.dylib")
    previous = os.environ.get("TZ")
    try:
        for zone in RTC_TIME_ZONES:
            os.environ["TZ"] = zone
            time.tzset()
            print(f"Process time zone: {zone} ({time.strftime('%z')})", flush=True)
            run_profiles(core, check_local_rtc=True)
    finally:
        if previous is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = previous
        time.tzset()


if __name__ == "__main__":
    main()

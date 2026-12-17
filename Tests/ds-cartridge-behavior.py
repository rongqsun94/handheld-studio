#!/usr/bin/env python3
"""Check DS cartridge save and infrared profiles using original ARM9 test code."""

import ctypes as C
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
STANDARD = ("ADAJ", "APAJ", "CPUJ")
INFRARED = ("IPKJ", "IPGJ")
ENHANCED = ("IRBJ", "IRAJ", "IREJ", "IRDJ")
FLASH_SIZE = 512 * 1024
FLASH_ADDRESS = 0x065432
VALUE = 0x5E
RESULT = 0x023F0040
MARKER = 0x31544C53

GUEST = """
#include <stdint.h>

#define AUXSPI (*(volatile uint16_t*)0x040001A0)
#define AUXDATA (*(volatile uint8_t*)0x040001A2)
#define EXMEMCNT (*(volatile uint16_t*)0x04000204)

static inline __attribute__((always_inline)) uint8_t exchange(uint8_t value, int last) {
    AUXSPI = last ? 0xA000 : 0xA040;
    AUXDATA = value;
    while (AUXSPI & 0x80) {}
    return AUXDATA;
}

static inline __attribute__((always_inline)) void command(uint8_t operation, int last) {
    if (HasInfrared) exchange(0, 0);
    exchange(operation, last);
}

static inline __attribute__((always_inline)) void address(void) {
    exchange((Address >> 16) & 255, 0);
    exchange((Address >> 8) & 255, 0);
    exchange(Address & 255, 0);
}

__attribute__((noreturn)) void probe(void) {
    EXMEMCNT &= ~(1 << 11);  // ARM9 owns Slot-1
    volatile uint32_t* result = (volatile uint32_t*)ResultAddress;
    if (HasInfrared) {
        exchange(0x08, 0);
        result[0] = exchange(0, 1);
    }
    command(0x03, 0);  // read the Flash page before programming
    address();
    result[1] = exchange(0, 1);
    if (Program && result[1] == 0xFF) {
        command(0x06, 1);  // write enable
        command(0x0A, 0);  // page write
        address();
        exchange(MarkerByte, 1);
    }
    command(0x03, 0);
    address();
    result[2] = exchange(0, 1);
    result[3] = Completed;
    for (;;) {}
}
"""


def compile_arm9_guest(source, **defines):
    target = source.with_suffix(".o")
    subprocess.run(["xcrun", "clang", "-target", "arm-none-eabi", "-mcpu=arm946e-s", "-marm",
                    "-O2", "-ffreestanding", "-fno-stack-protector", "-Wall", "-Wextra", "-Werror",
                    *(f"-D{name}={value}" for name, value in defines.items()),
                    "-c", source, "-o", target], check=True)
    relocations = subprocess.check_output(["xcrun", "llvm-objdump", "-r", "-j", ".text", target], text=True)
    assert "R_ARM_" not in relocations, f"ARM9 cartridge code requires linking:\n{relocations}"
    dump = subprocess.check_output(["xcrun", "llvm-objdump", "-s", "-j", ".text", target], text=True)
    code = bytearray()
    for line in dump.splitlines():
        if re.match(r"^\s+[0-9a-f]{4,8} ", line):
            for word in line.split()[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", word):
                    break
                code.extend(bytes.fromhex(word))
    assert code
    return code


def compile_guest(work, infrared, program):
    source = work / "ds-slot1.c"
    source.write_text(GUEST)
    code = compile_arm9_guest(source, HasInfrared=int(infrared), Program=int(program), Address=FLASH_ADDRESS,
                              ResultAddress=RESULT, MarkerByte=VALUE, Completed=MARKER)
    assert len(code) <= 1024
    return code


def crc16(data):
    crc = 0xFFFF
    for value in data:
        crc ^= value
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def nds_diagnostic(path, profile, code, decrypted=True, title=b"SLOT 1 PROBE"):
    assert len(title) <= 12 and len(code) <= 0xC000 - 0x4800
    rom = bytearray(0x20000)
    rom[:len(title)] = title
    rom[0x0C:0x12] = profile.encode() + b"00"
    if profile in ENHANCED:
        rom[0x12] = 2  # DS and DSi dual-mode header, like the Gen V cartridges.
        struct.pack_into("<I", rom, 0x1B0, 1)
    struct.pack_into("<8I", rom, 0x20, 0x4000, 0x02004800, 0x02004000, 0x800 + len(code),
                     0xC000, 0x02380000, 0x02380000, 4)
    struct.pack_into("<2I", rom, 0x80, len(rom), 0x4000)
    # The frontend checks this header field. The fixture contains no logo data.
    struct.pack_into("<H", rom, 0x15C, 0xCF56)
    struct.pack_into("<H", rom, 0x15E, crc16(rom[:0x15E]))
    if decrypted:
        struct.pack_into("<2I", rom, 0x4000, 0xE7FFDEFF, 0xE7FFDEFF)
    rom[0x4800:0x4800 + len(code)] = code
    struct.pack_into("<I", rom, 0xC000, 0xEAFFFFFE)  # ARM7 idles
    path.write_bytes(rom)


def build_bridge(work):
    source = ROOT / "Sources" / "RetroBridge"
    library = work / "bridge.dylib"
    subprocess.run(["xcrun", "clang", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-I", source / "include", source / "RetroBridge.c", "-o", library], check=True)
    return library


def configure_bridge(bridge):
    pointer = C.c_void_p
    memory = [pointer, C.c_uint, pointer, C.c_size_t]
    for name, args, result in (
        ("create", [C.c_char_p] * 4 + [pointer, C.c_size_t], pointer),
        ("destroy", [pointer], None),
        ("memory_size", [pointer, C.c_uint], C.c_size_t),
        ("read_memory", memory, C.c_bool),
        ("write_memory", memory, C.c_bool),
        ("run", [pointer], C.c_bool),
    ):
        function = getattr(bridge, f"rb_{name}")
        function.argtypes, function.restype = args, result
    return bridge


def bridge_at(work):
    return configure_bridge(C.CDLL(str(build_bridge(work))))


def start(bridge, core, rom, work):
    error = C.create_string_buffer(1024)
    session = bridge.rb_create(os.fsencode(core), os.fsencode(rom), os.fsencode(work), os.fsencode(work),
                               error, len(error))
    return session, error.value.decode(errors="replace")


def run(bridge, core, rom, work, initial_flash):
    session, error = start(bridge, core, rom, work)
    assert session, f"{rom.name}: {error}"
    try:
        assert bridge.rb_memory_size(session, 0) == FLASH_SIZE
        assert bridge.rb_write_memory(session, 0, initial_flash, len(initial_flash))
        for _ in range(25):
            assert bridge.rb_run(session)
        assert bridge.rb_memory_size(session, 2) == 4 * 1024 * 1024, "expected DS mode"
        system = C.create_string_buffer(4 * 1024 * 1024)
        assert bridge.rb_read_memory(session, 2, system, len(system))
        probe = struct.unpack_from("<4I", system, RESULT - 0x02000000)
        result = C.create_string_buffer(FLASH_SIZE)
        assert bridge.rb_read_memory(session, 0, result, len(result))
        return probe, result.raw
    finally:
        bridge.rb_destroy(session)


def main():
    core = ROOT / "Cores" / os.uname().machine / "melondsds_libretro.dylib"
    assert core.is_file(), core
    with tempfile.TemporaryDirectory(prefix="handheld-ds-slot1-") as temporary:
        work = Path(temporary)
        bridge = bridge_at(work)
        guests = {(infrared, program): compile_guest(work, infrared, program)
                  for infrared in (False, True) for program in (False, True)}
        blocked = work / "encrypted-secure-area-header.nds"
        nds_diagnostic(blocked, "IRBJ", guests[True, False], decrypted=False)
        session, error = start(bridge, core, blocked, work)
        if session:
            bridge.rb_destroy(session)
        assert session is None and "encrypted" in error and "BIOS" in error, error
        print("PASS DS core reports the native BIOS requirement for an encrypted secure-area header")
        for profile in STANDARD + INFRARED + ENHANCED:
            infrared = profile in INFRARED + ENHANCED
            rom = work / f"{profile}-diagnostic.nds"
            nds_diagnostic(rom, profile, guests[infrared, True])
            guest, saved = run(bridge, core, rom, work, bytes([0xFF]) * FLASH_SIZE)
            expected_id = 0xAA if infrared else 0
            assert guest == (expected_id, 0xFF, VALUE, MARKER), (profile, guest)
            assert saved[FLASH_ADDRESS] == VALUE and saved.count(b"\xff") == FLASH_SIZE - 1
            nds_diagnostic(rom, profile, guests[infrared, False])
            restored_guest, restored_save = run(bridge, core, rom, work, saved)
            assert restored_guest == (expected_id, VALUE, VALUE, MARKER), (profile, restored_guest)
            assert restored_save == saved, "read-only guest changed the imported Flash image"
            print(f"PASS {profile} 512 KiB Flash read/write and cold import"
                  + (" through IR passthrough" if infrared else "")
                  + (" in DS mode with an enhanced header" if profile in ENHANCED else ""))


if __name__ == "__main__":
    main()

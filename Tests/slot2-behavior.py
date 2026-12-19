#!/usr/bin/env python3
"""Boot original DS diagnostics and verify GBA bus reads, SRAM and Flash writeback."""

import argparse
import ctypes as C
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CORES = Path(os.environ.get("HANDHELD_CORES", ROOT / "Cores" / os.uname().machine))
FIXTURES = ROOT / ".build" / "fixtures"
GBA = FIXTURES / "varooom-3d.gba"
RESULT_ADDRESS = 0x023F0000
MARKER = 0x32544C53

ARM9 = """
.syntax unified
.arm
.section .text
    ldr r0, =0x04000204
    ldrh r1, [r0]
    bic r1, r1, #0x80
    strh r1, [r0]     @ let ARM9 own the GBA bus
    ldr r0, =0x023f0000
    ldr r1, =0x080000ac
    ldr r2, [r1]
    str r2, [r0]
    ldr r1, =0x0a000000
    ldrb r2, [r1]
    str r2, [r0, #4]
    cmp r2, #0xa5
    bne done
    mov r2, #0x6d
    strb r2, [r1, #2]
done:
    ldrb r2, [r1, #2]
    str r2, [r0, #8]
    ldr r2, =0x32544c53
    str r2, [r0, #12]
forever:
    b forever
.ltorg
"""

FLASH_ARM9 = r"""
.syntax unified
.arm
.section .text
.macro flash_command opcode
    mov r2, #0xaa
    strb r2, [r5]
    mov r2, #0x55
    strb r2, [r6]
    mov r2, #\opcode
    strb r2, [r5]
.endm
    ldr r0, =0x04000204
    ldrh r1, [r0]
    bic r1, r1, #0x80
    strh r1, [r0]
    ldr r0, =0x023f0000
    ldr r1, =0x080000ac
    ldr r2, [r1]
    str r2, [r0]
    ldr r4, =0x0a000000
    ldr r5, =0x0a005555
    ldr r6, =0x0a002aaa
    ldrb r7, [r4]
.if {program}
    flash_command 0xa0
    mov r2, #0x34
    strb r2, [r4, #2]
.endif
    ldrb r8, [r4, #2]
    flash_command 0xb0
    mov r2, #1
    strb r2, [r4]    @ hardware bank-select opcode takes one bank write
    ldrb r1, [r4]
    orr r7, r7, r1, lsl #8
    str r7, [r0, #4]
.if {program}
    flash_command 0xa0
    mov r2, #0x6d
    strb r2, [r4, #2]
.endif
    ldrb r1, [r4, #2]
    orr r8, r8, r1, lsl #8
    str r8, [r0, #8]
    ldr r2, =0x32544c53
    str r2, [r0, #12]
forever:
    b forever
.ltorg
"""

FLASH_COMMANDS_ARM9 = r"""
.syntax unified
.arm
.section .text
.macro flash_unlock
    mov r2, #0xaa
    strb r2, [r5]
    mov r2, #0x55
    strb r2, [r6]
.endm
.macro flash_command opcode
    flash_unlock
    mov r2, #\opcode
    strb r2, [r5]
.endm
.macro flash_bank number
    flash_command 0xb0
    mov r2, #\number
    strb r2, [r4]
.endm
.macro erase_sector address
    flash_command 0x80
    flash_unlock
    mov r2, #0x30
    strb r2, [\address]
.endm
    ldr r0, =0x04000204
    ldrh r1, [r0]
    bic r1, r1, #0x80
    strh r1, [r0]           @ let ARM9 own the GBA bus
    ldr r0, =0x023f0000
    ldr r1, =0x080000ac
    ldr r2, [r1]
    str r2, [r0]
    ldr r4, =0x0a000000
    ldr r5, =0x0a005555
    ldr r6, =0x0a002aaa
    ldr r7, =0x0a005000
    ldr r8, =0x0a002000
.if {phase} == 0
    flash_command 0x90
    ldrb r9, [r4]
    ldrb r10, [r4, #1]
    orr r9, r9, r10, lsl #8
    flash_command 0xf0
    strb r2, [r5]           @ NitroSDK follows the unlock/reset with a second F0
    ldrb r10, [r4]
    orr r9, r9, r10, lsl #16
    str r9, [r0, #4]

    erase_sector r5          @ erase bank 0 sector 5 via a non-sector-base address
    flash_command 0xa0
    mov r2, #0xaa
    strb r2, [r5]           @ both address and byte are also unlock markers
    flash_command 0xa0
    mov r2, #0xf0
    strb r2, [r5]           @ programming again only clears bits (AA & F0 = A0)
    ldrb r9, [r5]
    ldrb r10, [r7]
    orr r9, r9, r10, lsl #8

    flash_bank 1
    erase_sector r6          @ erase bank 1 sector 2 via a non-sector-base address
    flash_command 0xa0
    mov r2, #0xf0
    strb r2, [r6]           @ F0 is data here, despite also being a reset command
    ldrb r10, [r6]
    orr r9, r9, r10, lsl #16
    ldrb r10, [r8]
    orr r9, r9, r10, lsl #24
    str r9, [r0, #8]
.elseif {phase} == 1
    flash_bank 1
    flash_bank 2             @ unsupported bank must leave the current bank selected
    ldrb r9, [r4]
    flash_command 0xa0
    mov r2, #0x0b
    strb r2, [r4, #0x400]
    ldrb r10, [r4, #0x400]
    orr r9, r9, r10, lsl #8
    str r9, [r0, #4]
    flash_bank 0
    ldrb r9, [r4]
    ldrb r10, [r4, #0x400]
    orr r9, r9, r10, lsl #8
    str r9, [r0, #8]
.elseif {phase} == 2
    ldrb r9, [r5]
    ldrb r10, [r7]
    orr r9, r9, r10, lsl #8
    str r9, [r0, #4]
    flash_bank 1
    ldrb r9, [r6]
    ldrb r10, [r8]
    orr r9, r9, r10, lsl #8
    str r9, [r0, #8]
.elseif {phase} == 3
    flash_bank 1
    ldrb r9, [r4]
    str r9, [r0, #4]
    flash_command 0x80
    flash_unlock
    mov r2, #0x10
    strb r2, [r5]           @ correct chip erase affects both banks
    ldrb r9, [r4]
    flash_bank 0
    ldrb r10, [r4]
    orr r9, r9, r10, lsl #8
    str r9, [r0, #8]
.elseif {phase} == 4
    erase_sector r5          @ the legacy-core comparison never leaves allocated Flash
    ldrb r9, [r7]
    str r9, [r0, #4]
    ldrb r9, [r5]
    str r9, [r0, #8]
.elseif {phase} == 5
    flash_bank 1
    flash_command 0x80
    flash_unlock
    mov r2, #0x10
    strb r2, [r4]           @ a wrong final address must not erase anything
    ldrb r9, [r4]
    str r9, [r0, #4]
    flash_bank 0
    ldrb r9, [r4]
    str r9, [r0, #8]
.elseif {phase} == 6
    flash_bank 1
    ldr r11, =0x0a00ffff
    erase_sector r11         @ the final bus byte selects the final 4 KiB sector
    ldrb r9, [r11]
    str r9, [r0, #4]
    ldr r11, =0x0a00f000
    ldrb r9, [r11]
    str r9, [r0, #8]
.endif
    ldr r2, =0x32544c53
    str r2, [r0, #12]
forever:
    b forever
.ltorg
"""


def crc16(data):
    crc = 0xFFFF
    for value in data:
        crc ^= value
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def make_nds(work, arm9=ARM9):
    assembly = work / "arm9.s"
    elf = work / "arm9.o"
    assembly.write_text(arm9)
    subprocess.run(
        ["xcrun", "clang", "-target", "arm-none-eabi", "-mcpu=arm946e-s", "-c", assembly, "-o", elf],
        check=True,
    )
    dump = subprocess.check_output(
        ["xcrun", "llvm-objdump", "-s", "-j", ".text", elf], text=True
    )
    code = bytearray()
    for line in dump.splitlines():
        words = line.split()
        if words and re.fullmatch(r"[0-9a-f]{4,8}", words[0]):
            for word in words[1:5]:
                if not re.fullmatch(r"[0-9a-f]{8}", word):
                    break
                code.extend(bytes.fromhex(word))
    if not 64 <= len(code) <= 512:
        raise RuntimeError(f"Unexpected ARM9 payload length: {len(code)}")

    rom = bytearray(0x20000)
    rom[:11] = b"SLOT2 PROBE"
    rom[0x0C:0x12] = b"####00"
    # The NDS boot process replaces the first 0x800 bytes of the ARM9 secure-area window.
    struct.pack_into("<8I", rom, 0x20, 0x4000, 0x02004800, 0x02004000, 0x800 + len(code),
                     0x8000, 0x02380000, 0x02380000, 4)
    struct.pack_into("<2I", rom, 0x80, len(rom), 0x4000)
    struct.pack_into("<H", rom, 0x15C, crc16(rom[0xC0:0x15C]))
    struct.pack_into("<H", rom, 0x15E, crc16(rom[:0x15E]))
    rom[0x4800:0x4800 + len(code)] = code
    struct.pack_into("<I", rom, 0x8000, 0xEAFFFFFE)  # ARM7 idles
    path = work / "slot2-probe.nds"
    path.write_bytes(rom)
    return path


def bridge_at(work, *, opengl=False):
    lib = work / "bridge.dylib"
    source = ROOT / "Sources" / "RetroBridge"
    opengl_args = ["-DHANDHELD_NATIVE_OPENGL", source / "RetroGL.c", "-framework", "OpenGL"] if opengl else []
    subprocess.run(
        [ROOT / "Scripts/clang-retro-bridge.sh", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
         *opengl_args, "-o", lib],
        check=True,
    )
    bridge = C.CDLL(str(lib))
    pointer = C.c_void_p
    path = C.c_char_p
    bridge.rb_create_with_gba_slot.argtypes = [path, path, path, path, path, path, path, C.c_size_t]
    bridge.rb_create_with_gba_slot.restype = pointer
    bridge.rb_destroy.argtypes = [pointer]
    bridge.rb_run.argtypes = [pointer]
    bridge.rb_run.restype = C.c_bool
    bridge.rb_error.argtypes = [pointer]
    bridge.rb_error.restype = C.c_char_p
    bridge.rb_read_memory.argtypes = [pointer, C.c_uint, pointer, C.c_size_t]
    bridge.rb_read_memory.restype = C.c_bool
    bridge.rb_memory_size.argtypes = [pointer, C.c_uint]
    bridge.rb_memory_size.restype = C.c_size_t
    bridge.rb_state_size.argtypes = [pointer]
    bridge.rb_state_size.restype = C.c_size_t
    bridge.rb_cheats_supported.argtypes = [pointer]
    bridge.rb_cheats_supported.restype = C.c_bool
    if opengl:
        class Frame(C.Structure):
            _fields_ = [("pixels", pointer), ("width", C.c_uint), ("height", C.c_uint),
                        ("stride", C.c_size_t), ("sequence", C.c_uint64)]
        bridge.rb_frame.argtypes, bridge.rb_frame.restype = [pointer], Frame
        bridge.rb_create_ds_high_resolution.argtypes = [path] * 6 + [C.c_bool, C.c_uint, pointer, C.c_size_t]
        bridge.rb_create_ds_high_resolution.restype = pointer
    return bridge


def start(bridge, core, nds, work, save=None, *, scale=None):
    error = C.create_string_buffer(1024)
    paths = (core, nds, GBA, save, work / "system", work / "saves")
    encoded = [os.fsencode(path) if path else None for path in paths]
    if scale is not None:
        online = bridge.rb_create_ds_high_resolution(*encoded, False, scale, error, len(error))
    else:
        online = bridge.rb_create_with_gba_slot(*encoded, error, len(error))
    return online, error.value.decode("utf-8", errors="replace")


def run(bridge, core, nds, work, save=None, *, scale=None):
    session, error = start(bridge, core, nds, work, save, scale=scale)
    assert session, error
    try:
        for _ in range(20):
            assert bridge.rb_run(session), bridge.rb_error(session)
        if scale is not None:
            frame = bridge.rb_frame(session)
            assert frame.pixels and (frame.width, frame.height) == (256 * scale, 384 * scale)
        size = bridge.rb_memory_size(session, 2)
        assert size == 4 * 1024 * 1024
        ram = C.create_string_buffer(size)
        assert bridge.rb_read_memory(session, 2, ram, size)
        result = struct.unpack_from("<4I", ram.raw, RESULT_ADDRESS - 0x02000000)
        assert result[3] == MARKER, f"ARM9 probe did not finish: {result}"
        assert (bridge.rb_state_size(session) == 0) == (save is not None)
        assert bridge.rb_cheats_supported(session) == (save is None)
        return result[:3]
    finally:
        bridge.rb_destroy(session)


def verify_manifest_precedence(bridge, core, work, original):
    # The patched melonDS variants share this install name. Keep the real core intact.
    dependency = work / "melondsds_libretro.dylib"
    dependency.symlink_to(core)
    headers = ROOT / "Sources/RetroBridge"
    all_required = ("STUDIO_CORE_CAP_DS_OPENGL|STUDIO_CORE_CAP_DS_OPENGL_STATE|"
                    "STUDIO_CORE_CAP_DS_SLOT2_SRAM|STUDIO_CORE_CAP_DS_SLOT2_FLASH")
    incomplete = "STUDIO_CORE_CAP_DS_OPENGL|STUDIO_CORE_CAP_DS_SLOT2_SRAM"
    schema = "STUDIO_CORE_MANIFEST_SCHEMA_VERSION"
    markers = "test-core +slot2-sram1+opengl1+restore1"

    def shim(name, version, capabilities, manifest_schema=schema):
        output = work / f"{name}.dylib"
        subprocess.run(
            ["xcrun", "clang", "-std=c11", "-dynamiclib", "-Wall", "-Wextra", "-Werror",
             "-I", headers / "include", "-I", headers / "vendor", ROOT / "Tests/ds-capability-fixture.c",
             f'-DTEST_LIBRARY_VERSION="{version}"', f"-DTEST_MANIFEST_CAPABILITIES={capabilities}",
             f"-DTEST_MANIFEST_SCHEMA={manifest_schema}",
             "-Xlinker", "-reexport_library", "-Xlinker", dependency, "-rpath", "@loader_path", "-o", output],
            check=True,
        )
        return output

    save = work / "manifest-probe.sav"
    save.write_bytes(original)
    nds = make_nds(work)
    declared = shim("declared", "test-core", all_required)
    # Isolate each gate from rendering and save writes by deliberately omitting the next input it opens.
    for rom, attachment, scale in ((nds, work / "missing.sav", None), (work / "missing.nds", save, 3)):
        session, error = start(bridge, declared, rom, work, attachment, scale=scale)
        if session:
            bridge.rb_destroy(session)
        assert not session and "Could not open the game file" in error, (scale, error)

    for rejected in (shim("incomplete", markers, incomplete), shim("malformed", markers, all_required, f"{schema}+1")):
        for scale, reason in ((None, "does not safely preserve"), (3, "不支持 OpenGL 高清渲染")):
            session, error = start(bridge, rejected, nds, work, save, scale=scale)
            if session:
                bridge.rb_destroy(session)
            assert not session and reason in error, (rejected.name, scale, error)
            assert save.read_bytes() == original
    print("PASS declared DS capabilities override version markers for OpenGL and writable Slot-2")


def verify_flash(bridge, core, work, code, *, scale=None):
    bank_size = 64 * 1024
    source = work / "source-flash.sav"
    save = work / "working-flash.sav"
    contents = bytearray(index % 251 for index in range(2 * bank_size))
    contents[0], contents[bank_size] = 0x2A, 0x73
    contents[2] = contents[bank_size + 2] = 0xFF
    original = bytes(contents)
    source.write_bytes(original)
    save.write_bytes(source.read_bytes())

    nds = make_nds(work, FLASH_ARM9.format(program=0))
    assert run(bridge, core, nds, work, save, scale=scale) == (code, 0x732A, 0xFFFF)
    assert save.read_bytes() == original, "A read-only Flash session changed the working image"

    nds = make_nds(work, FLASH_ARM9.format(program=1))
    assert run(bridge, core, nds, work, save, scale=scale) == (code, 0x732A, 0x6D34)
    contents[2], contents[bank_size + 2] = 0x34, 0x6D
    assert save.read_bytes() == contents, "Flash writeback changed bytes outside the two programmed addresses"

    nds = make_nds(work, FLASH_ARM9.format(program=0))
    assert run(bridge, core, nds, work, save, scale=scale) == (code, 0x732A, 0x6D34)
    assert save.read_bytes() == contents, "A cold read changed the imported Flash image"
    assert source.read_bytes() == original, "The source save changed"
    renderer = f"OpenGL {scale}x" if scale else "software"
    print(f"PASS {renderer} Slot-2 selects both 64 KiB Flash banks, writes both, and cold reloads them")


def verify_flash_commands(bridge, core, work, code, *, scale=None, legacy=False):
    bank_size = 64 * 1024
    sector_size = 4 * 1024
    save = work / "command-flash.sav"
    contents = bytearray(index % 251 for index in range(2 * bank_size))
    contents[0], contents[bank_size] = 0x2a, 0x73
    contents[0x400] = contents[bank_size + 0x400] = 0xff
    original = bytes(contents)
    save.write_bytes(original)

    def probe(phase):
        nds = make_nds(work, FLASH_COMMANDS_ARM9.format(phase=phase))
        result = run(bridge, core, nds, work, save, scale=scale)
        assert result[0] == code
        return result[1:]

    if legacy:
        assert probe(4) == (original[0x5000], 0xff)
        contents[0x5555:0x6555] = b"\xff" * sector_size
        assert save.read_bytes() == contents, "The comparison core no longer reproduces the legacy erase bug"
        print("REPRO old Slot-2 starts erase at 0x5555, leaving sector start 0x5000 intact and erasing into the next sector")
        return

    assert probe(0) == (0x2a1362, 0xfff0ffa0), "Flash ID/reset, erase, or program bytes are wrong"
    contents[0x5000:0x6000] = b"\xff" * sector_size
    contents[bank_size + 0x2000:bank_size + 0x3000] = b"\xff" * sector_size
    contents[0x5555] = 0xa0
    contents[bank_size + 0x2aaa] = 0xf0
    assert save.read_bytes() == contents, "Sector operations changed neighboring or other-bank bytes"

    assert probe(1) == (0x0b73, 0xff2a), "An invalid bank number changed the selected bank"
    contents[bank_size + 0x400] = 0x0b
    assert save.read_bytes() == contents, "Invalid bank recovery changed another address"

    assert probe(2) == (0xffa0, 0xfff0), "A cold cartridge could not read the rewritten sectors"
    assert save.read_bytes() == contents

    assert probe(6) == (0xff, 0xff), "The last byte did not select the final Flash sector"
    contents[-sector_size:] = b"\xff" * sector_size
    assert save.read_bytes() == contents, "Erasing the last sector changed its neighbor or bank 0"

    assert probe(5) == (0x73, 0x2a), "A chip erase at the wrong address changed the Flash read array"
    assert save.read_bytes() == contents, "An invalid chip erase changed Flash data"
    assert probe(3) == (0x73, 0xffff), "The Flash chip erase missed a bank"
    assert save.read_bytes() == b"\xff" * (2 * bank_size), "Chip erase did not persist both Flash banks"
    assert probe(2) == (0xffff, 0xffff)
    renderer = f"OpenGL {scale}x" if scale else "software"
    print(f"PASS {renderer} Flash ID/reset, 4 KiB erases, command-looking data, bit clearing, bank isolation, chip erase and cold read")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    unified = CORES / "melondsds_unified_libretro.dylib"
    default_writable = unified if unified.is_file() else CORES / "melondsds_opengl_libretro.dylib"
    parser.add_argument("--software-core", type=Path, metavar="CORE",
                        default=default_writable, help="writable Slot-2 core to verify at 1x")
    parser.add_argument("--stock", type=Path, metavar="CORE", default=CORES / "melondsds_libretro.dylib",
                        help="unpatched reference core for the read-only and rejection checks")
    parser.add_argument("--opengl", type=Path, metavar="CORE", help="also verify 3x OpenGL Slot-2 writeback")
    parser.add_argument("--legacy-flash-check", type=Path, metavar="CORE",
                        help="reproduce the old unaligned sector erase without issuing an invalid bank command")
    args = parser.parse_args()
    if not GBA.is_file():
        raise SystemExit("Download the public fixtures with python3 Scripts/fetch-fixtures.py first.")
    with tempfile.TemporaryDirectory(prefix="handheld-slot2-") as temporary:
        work = Path(temporary)
        for folder in ("system", "saves"):
            (work / folder).mkdir()
        core = args.stock.resolve()
        patched = args.software_core.resolve()
        nds = make_nds(work)
        bridge = bridge_at(work, opengl=args.opengl is not None)
        gba = GBA.read_bytes()
        code = struct.unpack_from("<I", gba, 0xAC)[0]
        if args.legacy_flash_check:
            verify_flash_commands(bridge, args.legacy_flash_check.resolve(), work, code, legacy=True)
            return
        assert run(bridge, core, nds, work)[0] == code
        print("PASS DS ARM9 reads the game code of the attached GBA cartridge")

        original = bytes((index + 17) % 251 for index in range(32768))
        save = work / "working.sav"
        save.write_bytes(original)
        session, error = start(bridge, core, nds, work, save)
        if session:
            bridge.rb_destroy(session)
        assert not session and "does not safely preserve" in error, error
        assert save.read_bytes() == original
        print("PASS unpatched melonDS refuses writable attachments and preserves the save")

        if not patched.is_file():
            raise SystemExit("Build the shared writable core with ./Scripts/build-melonds.sh --unified and rerun.")

        assert run(bridge, patched, nds, work, save) == (code, original[0], original[2])
        assert save.read_bytes() == original, "A no-change session modified the working SRAM"
        print("PASS an untouched nonzero save survives a complete patched-core session")

        contents = bytearray(original)
        contents[0] = 0xA5
        save.write_bytes(contents)
        assert run(bridge, patched, nds, work, save) == (code, 0xA5, 0x6D)
        contents[2] = 0x6D
        assert save.read_bytes() == contents, "SRAM writeback unexpectedly changed other bytes"
        print("PASS ARM9 reads SRAM, changes one byte, and preserves the remaining 32 KiB")

        if args.opengl is not None:
            contents[2] = original[2]
            save.write_bytes(contents)
            assert run(bridge, args.opengl.resolve(), nds, work, save, scale=3) == (code, 0xA5, 0x6D)
            contents[2] = 0x6D
            assert save.read_bytes() == contents
            print("PASS OpenGL 3x Slot-2 renders and preserves the same writable SRAM behavior")

        verify_flash(bridge, patched, work, code)
        verify_flash_commands(bridge, patched, work, code)
        if args.opengl is not None:
            verify_flash(bridge, args.opengl.resolve(), work, code, scale=3)
            verify_flash_commands(bridge, args.opengl.resolve(), work, code, scale=3)
            verify_manifest_precedence(bridge, args.opengl.resolve(), work, original)
        assert GBA.read_bytes() == gba, "The original GBA ROM changed"


if __name__ == "__main__":
    main()

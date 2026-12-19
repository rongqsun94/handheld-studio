#!/usr/bin/env python3
"""Read firmware language values from Nintendo DS guest code on the packaged cores."""

import argparse
import ctypes as C
import os
from pathlib import Path
import runpy
import shutil
import struct
import tempfile


TESTS = Path(__file__).resolve().parent
CARTRIDGE = runpy.run_path(str(TESTS / "ds-cartridge-behavior.py"))
TRANSFER = runpy.run_path(str(TESTS / "ds-download-play-behavior.py"))
CORE_HELPERS = runpy.run_path(str(TESTS / "ds-rtc-behavior.py"))
RESULT = 0x023F0040
MARKER = 0x4C414E47
GUEST = """
#include <stdint.h>

__attribute__((noreturn)) void probe(void) {
    // Direct boot copies the active firmware user settings into the DSi/DS RAM mirror.
    uint16_t settings = *(volatile const uint16_t*)0x027FFCE4;
    volatile uint32_t* result = (volatile uint32_t*)ResultAddress;
    result[0] = settings & 7;
    result[1] = Completed;
    for (;;) {}
}
"""


def run_guest(bridge, session, result, word_count):
    try:
        for _ in range(30):
            assert bridge.rb_run(session)
        ram_bytes = bridge.rb_memory_size(session, 2)
        assert ram_bytes == 4 * 1024 * 1024, ram_bytes
        ram = C.create_string_buffer(ram_bytes)
        assert bridge.rb_read_memory(session, 2, ram, ram_bytes)
        return struct.unpack_from(f"<{word_count}I", ram, result - 0x02000000)
    finally:
        bridge.rb_destroy(session)


def boot(bridge, core, rom, profile, resolution, language, dns=None, gba=None):
    error = C.create_string_buffer(1024)
    save = profile / "Saves"
    save.mkdir(exist_ok=True)
    session = bridge.rb_create_ds_with_options(os.fsencode(core), os.fsencode(rom),
                                               os.fsencode(gba) if gba else None, None,
                                               os.fsencode(profile), os.fsencode(save), True, resolution,
                                               dns, language, error, len(error))
    assert session, error.value.decode(errors="replace")
    return run_guest(bridge, session, RESULT, 2)


def main(cores):
    with tempfile.TemporaryDirectory(prefix="hhs-ds-language-") as scratch:
        work = Path(scratch)
        source = work / "language-probe.c"
        source.write_text(GUEST)
        code = CARTRIDGE["compile_arm9_guest"](source, ResultAddress=RESULT, Completed=MARKER)
        rom = work / "Language Probe.nds"
        CARTRIDGE["nds_diagnostic"](rom, "ADAJ", code, title=b"LANG PROBE")

        transfer = TRANSFER["FIXTURE"]
        fixture = work / "native-fixture"
        system = transfer["build"](fixture)
        firmware_file = system / "firmware.bin"
        firmware = bytearray(firmware_file.read_bytes())
        for block in (0x3FE00, 0x3FF00):
            struct.pack_into("<H", firmware, block + 0x64, 0x40)  # Japanese, plus the original autostart bit.
            struct.pack_into("<H", firmware, block + 0x72, CARTRIDGE["crc16"](firmware[block:block + 0x70]))
        firmware_file.write_bytes(firmware)

        bridge = CORE_HELPERS["make_bridge"](work)
        ptr, string = C.c_void_p, C.c_char_p
        bridge.rb_create_ds_with_options.argtypes = [string] * 6 + [C.c_bool, C.c_uint, string, string, ptr, C.c_size_t]
        bridge.rb_create_ds_with_options.restype = ptr
        bridge.rb_create_ds_transfer_with_language.argtypes = [string] * 4 + [C.c_bool, C.c_bool, string, ptr, C.c_size_t]
        bridge.rb_create_ds_transfer_with_language.restype = ptr

        unified = cores / "melondsds_unified_libretro.dylib"
        software = unified if unified.is_file() else cores / "melondsds_clock_libretro.dylib"
        high_resolution = unified if unified.is_file() else cores / "melondsds_opengl_libretro.dylib"
        for core, resolution in ((software, 1), (high_resolution, 3)):
            for label, use_native, language, dns, wanted in (
                ("built-in", False, None, None, 1),
                ("native Japanese", True, None, None, 0),
                ("explicit Japanese", False, b"ja", None, 0),
                ("explicit French and custom DNS", True, b"fr", b"10.64.0.1", 2),
            ):
                profile = work / f"{resolution}x-{wanted}-{label}"
                if use_native:
                    shutil.copytree(system, profile)
                else:
                    profile.mkdir()
                observed = boot(bridge, core, rom, profile, resolution, language, dns)
                assert observed == (wanted, MARKER), (core.name, label, observed)
                print(f"PASS {resolution}× {label}: direct-boot guest language {observed[0]}")

        gba = cores.parents[1] / "Test Games" / "varooom-3d.gba"
        if not gba.is_file():
            gba = TESTS.parent / ".build/fixtures/varooom-3d.gba"
        assert gba.is_file(), "Run Scripts/fetch-fixtures.py to download the public GBA sample"
        profile = work / "slot-2"
        shutil.copytree(system, profile)
        observed = boot(bridge, high_resolution, rom, profile, 1, b"ja", gba=gba)
        assert observed == (0, MARKER), observed
        print("PASS Slot-2 with the public Varooom 3D cartridge: direct-boot guest language 0")

        infrared = cores / TRANSFER["CORE_NAME"]
        for label, language, wanted in (("native Japanese", None, (0, 0)), ("explicit French", b"fr", (2, 0))):
            profile = work / f"transfer-{wanted[0]}"
            shutil.copytree(system, profile)
            saves = profile / "Saves"
            saves.mkdir()
            error = C.create_string_buffer(1024)
            session = bridge.rb_create_ds_transfer_with_language(os.fsencode(infrared),
                      os.fsencode(fixture / "slot1-probe.nds"), os.fsencode(profile), os.fsencode(saves),
                      True, True, language, error, len(error))
            assert session, error.value.decode(errors="replace")
            observed = run_guest(bridge, session, transfer["SETTINGS_RESULT"], 3)
            assert observed == (*wanted, transfer["COMPLETED"]), (label, observed)
            print(f"PASS Download Play receiver {label}: firmware settings words {observed[:2]}")
        assert firmware_file.read_bytes() == firmware, "source firmware changed"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cores", nargs="?", type=Path, default=TESTS.parent / "Cores" / os.uname().machine)
    main(parser.parse_args().cores.resolve())

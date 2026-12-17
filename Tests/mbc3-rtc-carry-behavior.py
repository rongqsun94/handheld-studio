#!/usr/bin/env python3
"""Read the MBC3 day counter and carry through an original GB/GBC guest."""

import argparse
import ctypes as C
from pathlib import Path
import runpy
import struct
import subprocess
import tempfile
import time


TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
RGBDS = ROOT / ".build/rgbds-v1.0.4"
BRIDGE = runpy.run_path(str(TESTS / "fixture-behavior.py"))["Bridge"]
DAY_SECONDS = 86400
SAVE_RAM, RTC, SYSTEM_RAM = 0, 1, 2


def build_guest(work):
    assembly = TESTS / "mbc3-rtc-carry-guest.asm"
    obj = work / "rtc.o"
    subprocess.run([RGBDS / "rgbasm", "-o", obj, assembly], check=True)
    for extension, model in (("gb", []), ("gbc", ["-C"])):
        rom = work / f"rtc.{extension}"
        subprocess.run([RGBDS / "rgblink", "-o", rom, obj], check=True)
        subprocess.run([RGBDS / "rgbfix", *model, "-p", "0", "-v", "-m", "0x10",
                        "-r", "2", "-t", "MBC3 RTC TEST", rom], check=True)
        yield rom


def write_clock(bridge, session, elapsed, initial_day, status=0, clock=(12, 9, 4)):
    timestamp = int(time.time()) - elapsed
    registers = (*clock, initial_day & 0xff, (initial_day >> 8) | status)
    assert bridge.memory_size(session, RTC) == 48
    bridge.write(session, RTC, struct.pack("<10IQ", *registers, *registers, timestamp))


def verdict(bridge, session):
    bridge.frames(session, 20)
    data = bridge.read(session, SAVE_RAM)[:16]
    assert data[-1] == 0x99, f"guest did not deliver its readbacks: {data.hex()}"
    return data


def verify_elapsed(bridge, core, rom):
    cases = (
        ("short elapsed", 2, 1, 0, 3, 0),
        ("day 511 without wrap", 0, 511, 0, 511, 0),
        ("one ordinary wrap", 2, 511, 0, 1, 0x80),
        ("exact cycle", 2, 512, 0, 2, 0x80),
        ("cycle and one day", 2, 513, 0, 3, 0x80),
        ("two exact cycles", 2, 1024, 0, 2, 0x80),
        ("day high after cycle", 300, 513, 0, 301, 0x80),
        ("halted during cycle", 2, 513, 0x40, 2, 0x40),
        ("halted with prior carry", 300, 1024, 0xc0, 300, 0xc0),
        ("prior carry stays set", 2, 1, 0x80, 3, 0x80),
    )
    failures = []
    for label, initial, elapsed, status, day, expected_status in cases:
        with bridge.boot(core, rom) as session:
            write_clock(bridge, session, elapsed * DAY_SECONDS, initial, status)
            result = verdict(bridge, session)
        flags = (day >> 8) | expected_status
        expected = ((day & 0xff, flags), (day & 0xff, flags), (day & 0xff, flags & 0x7f))
        actual = tuple(tuple(result[offset:offset + 2]) for offset in (3, 8, 13))
        outcome = "PASS" if actual == expected else "FAIL"
        print(f"{outcome} {rom.suffix[1:].upper()} {label}: {actual} expected {expected}", flush=True)
        if actual != expected:
            failures.append(label)

    with bridge.boot(core, rom) as session:
        write_clock(bridge, session, 2, 511, clock=(59, 59, 23))
        result = verdict(bridge, session)
    if result[1:5] != bytes((0, 0, 0, 0x80)):
        failures.append("midnight rollover")
        print(f"FAIL {rom.suffix[1:].upper()} midnight rollover: {result[:5].hex()}", flush=True)
    else:
        print(f"PASS {rom.suffix[1:].upper()} midnight rollover", flush=True)
    return failures


def verify_previous_state(bridge, previous, core, rom):
    snapshot_size = bridge.bind("state_size", [C.c_void_p], C.c_size_t)
    arguments = [C.c_void_p, C.c_void_p, C.c_size_t]
    save = bridge.bind("save_state", arguments, C.c_bool)
    load = bridge.bind("load_state", arguments, C.c_bool)
    with bridge.boot(previous, rom) as session:
        write_clock(bridge, session, DAY_SECONDS, 74, 0x80)
        expected = verdict(bridge, session)
        assert bridge.read(session, SYSTEM_RAM)[:16] == expected
        snapshot = C.create_string_buffer(snapshot_size(session))
        assert len(snapshot) and save(session, snapshot, len(snapshot))
    with bridge.boot(core, rom) as session:
        write_clock(bridge, session, DAY_SECONDS, 121)
        assert verdict(bridge, session) != expected
        assert load(session, snapshot, len(snapshot))
        bridge.frames(session, 2)
        assert bridge.read(session, SYSTEM_RAM)[:16] == expected
    print(f"PASS {rom.suffix[1:].upper()} restores the previous mGBA build's guest snapshot", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("core", type=Path)
    parser.add_argument("--previous", type=Path, help="also read a guest snapshot from this build")
    args = parser.parse_args()
    core = args.core.resolve(strict=True)
    previous = args.previous.resolve(strict=True) if args.previous else None
    failures = []
    with tempfile.TemporaryDirectory(prefix="handheld-mbc3-carry-") as directory:
        work = Path(directory)
        library = work / "RetroBridge.dylib"
        source = ROOT / "Sources/RetroBridge"
        subprocess.run(["xcrun", "clang", "-dynamiclib", "-O2", "-I", source / "include",
                        source / "RetroBridge.c", "-o", library], check=True)
        bridge = BRIDGE(library, work)
        for rom in build_guest(work):
            failures.extend(verify_elapsed(bridge, core, rom))
            if previous:
                verify_previous_state(bridge, previous, core, rom)
    if failures:
        raise SystemExit("MBC3 failures: " + ", ".join(failures))


if __name__ == "__main__":
    main()

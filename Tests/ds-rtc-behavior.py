#!/usr/bin/env python3
"""Exercise DS RTC through an original cartridge on the signed native cores."""

import argparse
import ctypes as C
from datetime import datetime
import hashlib
import os
from pathlib import Path
import re
import runpy
import struct
import subprocess
import tempfile
import time
from zoneinfo import ZoneInfo


ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".build/ds-rtc-independent"
DIST_CORES = ROOT / "dist/Handheld Studio.app/Contents/Resources/Cores/arm64"
FILES = {
    "software": "melondsds_clock_libretro.dylib",
    "slot2": "melondsds_opengl_libretro.dylib",
    "opengl": "melondsds_opengl_libretro.dylib",
    "infrared": "melondsds_infrared_libretro.dylib",
}
CARTRIDGE = runpy.run_path(str(ROOT / "Tests/ds-cartridge-behavior.py"))
RAM_BASE = 0x02000000
REPORT_ADDRESS = 0x023F0080
PAUSE = 2.25
P = C.c_void_p
S = C.c_char_p


class Frame(C.Structure):
    _fields_ = [("pixels", P), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def compile_cpu(folder, is_arm7):
    name = "arm7" if is_arm7 else "arm9"
    cpu = "arm7tdmi" if is_arm7 else "arm946e-s"
    obj = folder / f"{name}.o"
    architecture = ["-DDIAGNOSTIC_ARM7"] if is_arm7 else []
    subprocess.run(["xcrun", "clang", "-target", "arm-none-eabi", f"-mcpu={cpu}", "-marm", "-O2",
                    "-ffreestanding", "-fno-stack-protector", "-Wall", "-Wextra", "-Werror",
                    *architecture, "-c", ROOT / "Tests/ds-rtc-guest.c", "-o", obj], check=True)
    relocations = subprocess.check_output(["xcrun", "llvm-objdump", "-r", "-j", ".text", obj], text=True)
    assert "R_ARM_" not in relocations, relocations
    contents = subprocess.check_output(["xcrun", "llvm-objdump", "-s", "-j", ".text", obj], text=True)
    words = (re.match(r"^\s+[0-9a-f]+ ((?:[0-9a-f]{8} ?)+)", line) for line in contents.splitlines())
    return bytes.fromhex("".join(word.group(1) for word in words if word))


def make_fixture(folder):
    with tempfile.TemporaryDirectory(prefix="ds-rtc-compile-", dir=folder) as temporary:
        work = Path(temporary)
        arm9 = compile_cpu(work, is_arm7=False)
        arm7 = compile_cpu(work, is_arm7=True)
    rom = folder / "ds-host-clock.nds"
    CARTRIDGE["nds_diagnostic"](rom, "ADAJ", arm9, title=b"RTC PROBE")
    image = bytearray(rom.read_bytes())
    struct.pack_into("<I", image, 0x3C, len(arm7))
    image[0xC000:0xC000 + len(arm7)] = arm7
    struct.pack_into("<H", image, 0x15E, CARTRIDGE["crc16"](image[:0x15E]))
    rom.write_bytes(image)
    return rom


def make_bridge(folder):
    library = folder / "ds-rtc-bridge.dylib"
    source = ROOT / "Sources/RetroBridge"
    subprocess.run([ROOT / "Scripts/clang-retro-bridge.sh", "-std=c11", "-dynamiclib", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-DHANDHELD_NATIVE_OPENGL",
                    source / "RetroGL.c",
                    "-framework", "OpenGL", "-o", library], check=True)
    bridge = C.CDLL(str(library))
    for name, inputs, output in (
        ("create", [S] * 4 + [P, C.c_size_t], P),
        ("create_with_gba_slot", [S] * 6 + [P, C.c_size_t], P),
        ("create_ds_high_resolution", [S] * 6 + [C.c_bool, C.c_uint, P, C.c_size_t], P),
        ("run", [P], C.c_bool),
        ("reset", [P], None),
        ("destroy", [P], None),
        ("error", [P], S),
        ("library_version", [P], S),
        ("set_input", [P, C.c_uint16, C.c_int16, C.c_int16, C.c_bool], None),
        ("memory_size", [P, C.c_uint], C.c_size_t),
        ("read_memory", [P, C.c_uint, P, C.c_size_t], C.c_bool),
        ("state_size", [P], C.c_size_t),
        ("save_state", [P, P, C.c_size_t], C.c_bool),
        ("load_state", [P, P, C.c_size_t], C.c_bool),
        ("set_fast_forward", [P, C.c_bool], None),
        ("set_ds_host_clock", [P, C.c_bool], C.c_bool),
        ("frame", [P], Frame),
    ):
        function = getattr(bridge, "rb_" + name)
        function.argtypes, function.restype = inputs, output
    return bridge


def start(bridge, folder, core, role, rom, slot2):
    bios, saves = folder / "system", folder / "saves"
    bios.mkdir(exist_ok=True)
    saves.mkdir(exist_ok=True)
    gba, save = None, None
    if slot2:
        gba = ROOT / ".build/fixtures/varooom-3d.gba"
        assert gba.is_file(), "Download Varooom 3D using Scripts/fetch-fixtures.py."
        save = folder / "Slot-2 Working.sav"
        save.write_bytes(b"\xff" * 32768)
    error = C.create_string_buffer(1024)
    sources = [os.fsencode(path) if path else None for path in (core, rom, gba, save, bios, saves)]
    if role == "opengl":
        session = bridge.rb_create_ds_high_resolution(*sources, False, 3, error, len(error))
    elif slot2:
        session = bridge.rb_create_with_gba_slot(*sources, error, len(error))
    else:
        sources = sources[:2] + sources[4:]
        session = bridge.rb_create(*sources, error, len(error))
    assert session, error.value
    return session


def run(bridge, session, frames=6):
    for _ in range(frames):
        assert bridge.rb_run(session), bridge.rb_error(session)


def live_clock(raw, zone):
    calendar = raw[:4] + bytes([raw[4] & 0x3f]) + raw[5:7]
    assert all((byte & 15) <= 9 for byte in calendar), calendar.hex()
    year, month, day, weekday, hour, minute, second = [value - (value >> 4) * 6 for value in calendar]
    stamp = datetime(2000 + year, month, day, hour, minute, second, tzinfo=zone)
    assert (stamp.weekday() + 1) % 7 == weekday, (stamp, weekday, raw.hex())
    return stamp.timestamp()


def probe(bridge, session, zone, label, native_scale):
    data = C.create_string_buffer(4 * 1024 * 1024)
    assert bridge.rb_memory_size(session, 2) == len(data)
    assert bridge.rb_read_memory(session, 2, data, len(data))
    raw, sequence, marker = struct.unpack_from("<8sII", data, REPORT_ADDRESS - RAM_BASE)
    assert marker == 0x31435452 and sequence > 0 and raw[7] & 2, (raw.hex(), sequence, marker)
    clock = live_clock(raw, zone)
    frame = bridge.rb_frame(session)
    scale = native_scale
    assert (frame.width, frame.height) == (256 * scale, 384 * scale)
    colors = [C.string_at(frame.pixels + (64 * scale) * frame.stride + (16 + 32 * i) * scale * 4, 4)
              for i in range(8)]
    assert all(abs(color[2] - 170) <= 5 for color in colors), colors
    visible = bytes((color[0] >> 3) | ((color[1] >> 3) << 4) for color in colors)
    # The displayed scan can lag the ARM7's most recent sample by one frame.
    assert visible[7] == raw[7] and abs(live_clock(visible, zone) - clock) <= 1, (raw.hex(), visible.hex())
    host = time.time()
    print(f"{label}: raw {raw.hex()} guest {int(clock)} Mac {host:.3f} frame {sequence}", flush=True)
    return clock, host


def near_host(sample):
    clock, host = sample
    assert -2.0 <= clock - host <= 1.0, sample


def verify_brightness_reset(bridge, folder, core, role, rom, zone):
    session = start(bridge, folder, core, role, rom, slot2=False)
    data = C.create_string_buffer(4 * 1024 * 1024)

    def brightness():
        assert bridge.rb_read_memory(session, 2, data, len(data))
        marker, registers = struct.unpack_from("<II", data, REPORT_ADDRESS + 12 - RAM_BASE)
        assert marker == 0x31435452, f"missing clock guest marker: {marker:#x}"
        return registers

    try:
        run(bridge, session)
        assert brightness() == 0, f"unexpected boot brightness: {brightness():#x}"
        bridge.rb_set_input(session, 1 << 8, 0, 0, False)  # Libretro joypad A
        run(bridge, session)
        assert brightness() == 0x4008800C, f"guest did not change both registers: {brightness():#x}"
        bridge.rb_set_input(session, 0, 0, 0, False)
        run(bridge, session)
        size = bridge.rb_state_size(session)
        checkpoint = C.create_string_buffer(size) if size else None
        if checkpoint is not None:
            assert bridge.rb_save_state(session, checkpoint, size)
        bridge.rb_reset(session)
        run(bridge, session)
        assert brightness() == 0, f"game brightness survived reset: {brightness():#x}"
        probe(bridge, session, zone, "reset display brightness", 3 if role == "opengl" else 1)
        if checkpoint is not None:
            assert bridge.rb_load_state(session, checkpoint, size)
            run(bridge, session)
            assert brightness() == 0x4008800C, f"saved display brightness was lost: {brightness():#x}"
    finally:
        bridge.rb_destroy(session)


def verify(bridge, folder, core, role, rom, zone, slot2=False):
    print(f"=== {role} {core.name} sha256={hashlib.sha256(core.read_bytes()).hexdigest()} "
          f"writable Slot-2={slot2} ===", flush=True)
    session = start(bridge, folder, core, role, rom, slot2)
    scale = 3 if role == "opengl" else 1

    def observe(label):
        return probe(bridge, session, zone, label, scale)

    def after_pause(label):
        time.sleep(PAUSE)
        run(bridge, session)
        return observe(label)

    try:
        assert bridge.rb_set_ds_host_clock(session, False), bridge.rb_library_version(session)
        run(bridge, session)
        idle = observe("normal startup")
        near_host(idle)
        size = bridge.rb_state_size(session)
        assert bool(size) != slot2, "Writable Slot-2 explicitly disables snapshots"
        checkpoint = None
        if size:
            checkpoint = C.create_string_buffer(size)
            assert bridge.rb_save_state(session, checkpoint, size)
        stopped = after_pause("host sync off, after pause")
        assert stopped[0] - idle[0] <= 1 and stopped[1] - stopped[0] >= 2
        bridge.rb_set_fast_forward(session, True)
        run(bridge, session, 180)
        bridge.rb_set_fast_forward(session, False)
        fast = observe("host sync off, 180 unthrottled frames")
        assert 2 <= fast[0] - stopped[0] <= 4
        if checkpoint is not None:
            assert bridge.rb_load_state(session, checkpoint, size)
            run(bridge, session)
            restored = observe("host sync off, restored guest checkpoint")
            assert abs(restored[0] - idle[0]) <= 1
        assert bridge.rb_set_ds_host_clock(session, True)
        run(bridge, session)
        near_host(observe("enabled live, caught up"))
        synced = after_pause("host sync on, after pause")
        near_host(synced)
        bridge.rb_set_fast_forward(session, True)
        run(bridge, session, 180)
        bridge.rb_set_fast_forward(session, False)
        turbo = observe("host sync on, 180 unthrottled frames")
        near_host(turbo)
        assert abs((turbo[0] - synced[0]) - (turbo[1] - synced[1])) <= 1.2
        if checkpoint is not None:
            assert bridge.rb_load_state(session, checkpoint, size)
            run(bridge, session)
            near_host(observe("host sync on, restored same guest checkpoint"))
        bridge.rb_reset(session)
        run(bridge, session)
        near_host(after_pause("host sync on, after reset and pause"))
        assert bridge.rb_set_ds_host_clock(session, False)
        run(bridge, session)
        before_off = observe("disabled live")
        after_off = after_pause("disabled live, after pause")
        assert after_off[0] - before_off[0] <= 1
        bridge.rb_reset(session)
        run(bridge, session)
        reset_off = observe("reset with host sync off")
        near_host(reset_off)
        reset_paused = after_pause("host sync off, after reset and pause")
        assert reset_paused[0] - reset_off[0] <= 1
    finally:
        bridge.rb_destroy(session)

    session = start(bridge, folder, core, role, rom, slot2)
    try:
        assert bridge.rb_set_ds_host_clock(session, False)
        run(bridge, session)
        cold_off = probe(bridge, session, zone, "cold reboot with host sync off", scale)
        near_host(cold_off)
        time.sleep(PAUSE)
        run(bridge, session)
        cold_paused = probe(bridge, session, zone, "cold reboot, sync off after pause", scale)
        assert cold_paused[0] - cold_off[0] <= 1
        assert bridge.rb_set_ds_host_clock(session, True)
        run(bridge, session)
        near_host(probe(bridge, session, zone, "cold session switched live to host sync on", scale))
    finally:
        bridge.rb_destroy(session)
    print("PASS live on/off, reboot, turbo and clock policy across reset and supported states", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cores", type=Path, default=DIST_CORES)
    parser.add_argument("--core", action="append", choices=FILES)
    parser.add_argument("--time-zone", default="UTC")
    parser.add_argument("--output", type=Path, default=WORK)
    parser.add_argument("--build-only", action="store_true")
    parser.add_argument("--verify-brightness-reset", action="store_true")
    parser.add_argument("--skip-writable", action="store_true")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    rom = make_fixture(output)
    print(f"{rom}: {hashlib.sha256(rom.read_bytes()).hexdigest()}", flush=True)
    if args.build_only:
        return
    os.environ["TZ"] = args.time_zone
    time.tzset()
    zone = ZoneInfo(args.time_zone)
    bridge = make_bridge(output)
    for role in args.core or FILES:
        unified = args.cores / "melondsds_unified_libretro.dylib"
        core = (unified if role != "infrared" and unified.is_file() else args.cores / FILES[role]).resolve()
        with tempfile.TemporaryDirectory(prefix=f"ds-rtc-{role}-", dir=output) as temporary:
            if args.verify_brightness_reset:
                verify_brightness_reset(bridge, Path(temporary), core, role, rom, zone)
            else:
                verify(bridge, Path(temporary), core, role, rom, zone)
        if args.verify_brightness_reset:
            continue
        if role in ("slot2", "opengl") and not args.skip_writable:
            with tempfile.TemporaryDirectory(prefix=f"ds-rtc-{role}-slot2-", dir=output) as temporary:
                verify(bridge, Path(temporary), core, role, rom, zone, slot2=True)


if __name__ == "__main__":
    main()

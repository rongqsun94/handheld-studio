#!/usr/bin/env python3
"""Exercise DS cartridge infrared and the H8 accessory using original test firmware."""

import argparse
from contextlib import contextmanager
import ctypes as C
import os
from pathlib import Path
import runpy
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time


CARTRIDGE = runpy.run_path(str(Path(__file__).with_name("ds-cartridge-behavior.py")))
ROOT = CARTRIDGE["ROOT"]
GUEST = Path(__file__).with_name("ds-walker-guest.c")
RAM_SIZE = 4 * 1024 * 1024
RAM_BASE = 0x02000000
FLASH_SIZE = CARTRIDGE["FLASH_SIZE"]
FLASH_ADDRESS = 0x65840
ACCESSORY_RECORD_ADDRESS = 0x4220
LCD_WIDTH, LCD_HEIGHT = 96, 64
MAGIC = 0x31574B44
RESULT = struct.Struct("<8I8s")
WAITING, PASSED, FAILED = 1, 3, 4
EXPECTED = bytes.fromhex("52 A8 C0 D5 7E 69 18 0B")
FLASH_RECORD = b"PWIR" + EXPECTED
EEPROM_RECORD = b"H8PASS"
OK_ROWS = (".###..#...#", "#...#.#..#.", "#...#.#.#..", "#...#.##...", "#...#.#.#..", "#...#.#..#.", ".###..#...#")


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def build_rom(work, output):
    output.parent.mkdir(parents=True, exist_ok=True)
    source = work / GUEST.name
    shutil.copyfile(GUEST, source)
    code = CARTRIDGE["compile_arm9_guest"](source, ResultAddress=CARTRIDGE["RESULT"],
                                           Magic=MAGIC, FlashAddress=FLASH_ADDRESS)
    CARTRIDGE["nds_diagnostic"](output, "IPKJ", code, title=b"IR LINK TEST")


@contextmanager
def ds_session(bridge, core, rom, work, flash, room=None):
    paths = dict.fromkeys(["HANDHELD_DS_IR_LOCAL", "HANDHELD_DS_IR_PEER", "HANDHELD_DS_PLAYER",
                          "HANDHELD_DS_WIFI_LOCAL", "HANDHELD_DS_WIFI_PEER"])
    if room:
        paths["HANDHELD_DS_IR_LOCAL"] = str(room / "ds.sock")
        paths["HANDHELD_DS_IR_PEER"] = str(room / "walker.sock")
    previous = {key: os.environ.pop(key, None) for key in paths}
    os.environ.update({key: value for key, value in paths.items() if value is not None})
    try:
        work.mkdir()
        session, reason = CARTRIDGE["start"](bridge, core, rom, work)
        assert session, reason
        try:
            assert bridge.rb_memory_size(session, 0) == FLASH_SIZE
            assert bridge.rb_write_memory(session, 0, flash, len(flash))
            assert bridge.rb_memory_size(session, 2) == RAM_SIZE
            yield session
        finally:
            bridge.rb_destroy(session)
    finally:
        for key, old in previous.items():
            if old is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = old


def result_at(bridge, session, ram):
    assert bridge.rb_read_memory(session, 2, ram, len(ram))
    return RESULT.unpack_from(ram, CARTRIDGE["RESULT"] - RAM_BASE)


def run_frames(bridge, session, count):
    for _ in range(count):
        assert bridge.rb_run(session)


def ds_picture(bridge, session, output):
    frame = bridge.rb_frame(session)
    assert frame.pixels and (frame.width, frame.height) == (256, 384)
    red, green, blue = C.string_at(frame.pixels + 80 * frame.stride + 20 * 4, 3)
    assert green > 2 * red and green > 2 * blue, (red, green, blue)
    if output:
        pixels = bytearray()
        for row in range(frame.height):
            rgba = C.string_at(frame.pixels + row * frame.stride, 4 * frame.width)
            rgb = bytearray(3 * frame.width)
            for channel in range(3):
                rgb[channel::3] = rgba[channel::4]
            pixels.extend(rgb)
        output.write_bytes(f"P6\n{frame.width} {frame.height}\n255\n".encode() + pixels)


def region_matches(pixels, x, y, rows):
    for offset, row in enumerate(rows):
        start = LCD_WIDTH * (y + offset) + x
        if pixels[start:start + len(row)] != bytes(0 if cell == "#" else 255 for cell in row):
            return False
    return True


def accessory_picture(stream, output, restored=False):
    frame_bytes = LCD_WIDTH * LCD_HEIGHT
    stream.seek(0)
    while frame := stream.read(1 + frame_bytes):
        assert frame[0] == ord("F") and len(frame) == 1 + frame_bytes, "invalid accessory display frame"
        pixels = frame[1:]
        if restored:
            matches = (region_matches(pixels, 17, 32, (".#",)) and
                       region_matches(pixels, 42, 24, ("...........",) * 7))
        else:
            matches = region_matches(pixels, 42, 24, OK_ROWS)
        if matches:
            if output:
                output.write_bytes(f"P5\n{LCD_WIDTH} {LCD_HEIGHT}\n255\n".encode() + pixels)
            return
    raise AssertionError("the H8 diagnostic never drew the expected display")


@contextmanager
def accessory_process(host, firmware, eeprom, room):
    with tempfile.TemporaryFile() as video, tempfile.TemporaryFile() as diagnostics:
        helper = subprocess.Popen([host, firmware, eeprom, room / "walker.sock", room / "ds.sock"],
                                  stdin=subprocess.PIPE, stdout=video, stderr=diagnostics)
        try:
            yield helper, video, diagnostics
        finally:
            if helper.poll() is None:
                helper.kill()
                helper.wait(timeout=5)
            helper.stdin.close()


def finish_accessory(helper):
    helper.communicate(input=b"q", timeout=5)
    assert helper.returncode == 0, "accessory did not quit and persist EEPROM cleanly"


def run_pair(bridge, session, ram, host, firmware, eeprom, room, screenshots):
    assert (room / "ds.sock").is_socket(), "DS endpoint must bind before the accessory starts"
    with accessory_process(host, firmware, eeprom, room) as (helper, video, diagnostics):
        observed = result_at(bridge, session, ram)
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline and helper.poll() is None:
            run_frames(bridge, session, 1)
            observed = result_at(bridge, session, ram)
            assert observed[1] != FAILED, observed
            if observed[1] == PASSED:
                break
            time.sleep(1 / 120)
        else:
            diagnostics.seek(0)
            raise AssertionError(f"DS/H8 exchange timed out {observed!r}: {diagnostics.read()!r}")

        assert observed[:3] == (MAGIC, PASSED, 0xAA), observed
        assert observed[3] >= 1 and observed[4:8] == (1, 1, 3, 0), observed
        assert observed[8] == EXPECTED, observed
        run_frames(bridge, session, 20)
        ds_picture(bridge, session, screenshots / "ds-walker.ppm" if screenshots else None)
        time.sleep(0.2)  # Allow the accessory to publish its updated LCD frame.
        finish_accessory(helper)
        accessory_picture(video, screenshots / "walker-lcd.pgm" if screenshots else None)


def reopen_accessory(host, firmware, eeprom, room, screenshots):
    endpoint = room / "ds.sock"
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as receiver:
        receiver.bind(str(endpoint))
        receiver.settimeout(5)
        try:
            with accessory_process(host, firmware, eeprom, room) as (helper, video, _):
                packet, sender = receiver.recvfrom(184)
                assert packet == b"\x56" and sender == str(room / "walker.sock"), (packet, sender)
                time.sleep(0.2)
                finish_accessory(helper)
                accessory_picture(video, screenshots / "walker-restored.pgm" if screenshots else None, restored=True)
        finally:
            endpoint.unlink()
    assert not (room / "walker.sock").exists()


def verify(work, core, host, screenshots):
    fixture = work / "accessory"
    subprocess.run([sys.executable, ROOT / "Tests/ds-walker-h8-fixture.py", "--output", fixture], check=True)
    firmware = fixture / "Accessory-Diagnostic.bin"
    eeprom = fixture / "Accessory-EEPROM.bin"
    eeprom_before = eeprom.read_bytes()
    assert len(eeprom_before) == 65536 and len(firmware.read_bytes()) == 49152
    assert eeprom_before[ACCESSORY_RECORD_ADDRESS:ACCESSORY_RECORD_ADDRESS + len(EEPROM_RECORD)] == b"\xff" * len(EEPROM_RECORD)

    rom = work / "DS-Walker-Link.nds"
    build_rom(work, rom)
    bridge = CARTRIDGE["bridge_at"](work)
    bridge.rb_frame.argtypes = [C.c_void_p]
    bridge.rb_frame.restype = Frame
    room = work / "room"
    room.mkdir(mode=0o700)
    ram = C.create_string_buffer(RAM_SIZE)
    flash_before = b"\xff" * FLASH_SIZE
    with ds_session(bridge, core, rom, work / "ds", flash_before, room) as session:
        run_frames(bridge, session, 15)
        initial = result_at(bridge, session, ram)
        assert initial[:8] == (MAGIC, WAITING, 0xAA, 0, 0, 0, 0, 0), initial
        run_pair(bridge, session, ram, host, firmware, eeprom, room, screenshots)
        assert not (room / "walker.sock").exists()
        flash = C.create_string_buffer(FLASH_SIZE)
        assert bridge.rb_read_memory(session, 0, flash, len(flash))
        assert flash.raw == flash_before[:FLASH_ADDRESS] + FLASH_RECORD + flash_before[FLASH_ADDRESS + len(FLASH_RECORD):]

    assert not (room / "ds.sock").exists()
    expected_eeprom = (eeprom_before[:ACCESSORY_RECORD_ADDRESS] + EEPROM_RECORD +
                       eeprom_before[ACCESSORY_RECORD_ADDRESS + len(EEPROM_RECORD):])
    assert eeprom.read_bytes() == expected_eeprom, "H8 SCI3 verification did not persist its SPI EEPROM marker"
    print("PASS original H8 and DS programs exchanged the complete Slot-1 infrared frames and drew both displays")

    with ds_session(bridge, core, rom, work / "cold", flash.raw) as session:
        run_frames(bridge, session, 20)
        reopened = result_at(bridge, session, ram)
        assert reopened[:8] == (MAGIC, WAITING, 0xAA, 0, 0, 0, 0, 1), reopened
    reopen_accessory(host, firmware, eeprom, room, screenshots)
    assert eeprom.read_bytes() == expected_eeprom
    print("PASS both DS Flash and H8 EEPROM records survived cold boots, with both sockets cleaned")


def main():
    cores = ROOT / "Cores" / os.uname().machine
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=cores / "melondsds_infrared_libretro.dylib")
    parser.add_argument("--host", type=Path, default=cores / "pocketwalker-host")
    parser.add_argument("--emit-rom", type=Path, help="build the original DS program without running it")
    parser.add_argument("--screenshots", type=Path, help="save the two verified diagnostic framebuffers")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="hhwalker-", dir="/tmp") as directory:
        work = Path(directory)
        if args.emit_rom:
            build_rom(work, args.emit_rom)
            return
        core, host = args.core.resolve(), args.host.resolve()
        assert core.is_file() and os.access(host, os.X_OK), (core, host)
        if args.screenshots:
            args.screenshots.mkdir(parents=True, exist_ok=True)
        verify(work, core, host, args.screenshots)


if __name__ == "__main__":
    main()

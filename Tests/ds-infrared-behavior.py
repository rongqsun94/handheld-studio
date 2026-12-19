#!/usr/bin/env python3
"""Build and run original DS Slot-1 infrared diagnostics through the app's native bridge."""

import argparse
from concurrent.futures import ProcessPoolExecutor
import ctypes as C
import multiprocessing
import os
from pathlib import Path
import runpy
import shutil
import socket
import struct
import tempfile
import time


CARTRIDGE = runpy.run_path(str(Path(__file__).with_name("ds-cartridge-behavior.py")))
ROOT = CARTRIDGE["ROOT"]
GUEST = Path(__file__).with_name("ds-infrared-guest.c")
SYSTEM_RAM = 2
RAM_BASE = 0x02000000
FLASH_ADDRESS = 0x65400
BLANK_FLASH = bytes([0xFF]) * CARTRIDGE["FLASH_SIZE"]
MAGIC = 0x31524944
RESULT = struct.Struct("<8I184sI")
WAITING = 1
PASSED = 2
PAYLOADS = tuple(bytes((seed + 29 * index) & 0xFF for index in range(count))
                 for seed, count in ((0x4B, 184), (0x93, 7)))


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def build_roms(work, output):
    output.mkdir(parents=True, exist_ok=True)
    roms = []
    for seat, (letter, profile) in enumerate((("A", "IRBJ"), ("B", "IRAJ"))):
        source = work / f"ds-ir-{letter}.c"
        shutil.copyfile(GUEST, source)
        code = CARTRIDGE["compile_arm9_guest"](source, Seat=seat, ResultAddress=CARTRIDGE["RESULT"],
                                               Magic=MAGIC, FlashAddress=FLASH_ADDRESS)
        rom = output / f"DS-Infrared-{letter}.nds"
        CARTRIDGE["nds_diagnostic"](rom, profile, code, title=f"DS IR {letter}".encode("ascii"))
        roms.append(rom)
    return roms


def measure(bridge, session, ram):
    assert bridge.rb_read_memory(session, SYSTEM_RAM, ram, len(ram))
    return RESULT.unpack_from(ram, CARTRIDGE["RESULT"] - RAM_BASE)


def snapshot(bridge, session, seat, passed, restored, output):
    frame = bridge.rb_frame(session)
    assert frame.pixels and (frame.width, frame.height) == (256, 384), (frame.width, frame.height)
    r, g, b = C.string_at(frame.pixels + 88 * frame.stride + 20 * 4, 3)
    if passed:
        assert g > r * 2 and g > b * 2, (seat, r, g, b)
    else:
        assert r > g and g > b * 2, (seat, r, g, b)
    saved_pixel = C.string_at(frame.pixels + 174 * frame.stride + 96 * 4, 3)
    assert (min(saved_pixel) > 180) == restored, (seat, restored, saved_pixel)
    if output:
        pixels = bytearray()
        for row in range(frame.height):
            rgba = C.string_at(frame.pixels + row * frame.stride, 4 * frame.width)
            rgb = bytearray(3 * frame.width)
            for channel in range(3):
                rgb[channel::3] = rgba[channel::4]
            pixels.extend(rgb)
        output.write_bytes(f"P6\n{frame.width} {frame.height}\n255\n".encode() + pixels)


def wait_for_peer(ready_peer):
    deadline = time.monotonic() + 15
    while not ready_peer.exists():
        assert time.monotonic() < deadline, f"Other diagnostic did not boot: {ready_peer}"
        time.sleep(0.01)


def check_rejected_datagrams(local, peer):
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as oversized, \
         socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as unrelated:
        second_path = peer.with_name("other")
        oversized.bind(str(peer))
        unrelated.bind(str(second_path))
        try:
            oversized.sendto(bytes(185), str(local))
            unrelated.sendto(b"unexpected sender", str(local))
        finally:
            peer.unlink()
            second_path.unlink()


def run_seat(bridge_path, core, rom, room, seat, mode, frames=None, imported=None):
    local, peer = room / str(seat), room / str(1 - seat)
    environment = {key: os.environ.pop(key, None) for key in ("HANDHELD_DS_IR_LOCAL", "HANDHELD_DS_IR_PEER")}
    if mode in ("alone", "pair"):
        os.environ["HANDHELD_DS_IR_LOCAL"] = str(local)
        os.environ["HANDHELD_DS_IR_PEER"] = str(peer)
    try:
        work = room / f"seat-{seat}"
        work.mkdir()
        bridge = C.CDLL(str(bridge_path))
        CARTRIDGE["configure_bridge"](bridge)
        bridge.rb_frame.argtypes = [C.c_void_p]
        bridge.rb_frame.restype = Frame
        bridge.rb_snapshots_supported.argtypes, bridge.rb_snapshots_supported.restype = [C.c_void_p], C.c_bool
        bridge.rb_state_size.argtypes, bridge.rb_state_size.restype = [C.c_void_p], C.c_size_t
        session, error = CARTRIDGE["start"](bridge, core, rom, work)
        assert session, error
        try:
            accessory_active = mode in ("alone", "pair")
            assert bridge.rb_snapshots_supported(session) != accessory_active
            if accessory_active:
                assert bridge.rb_state_size(session) == 0, "active IR must block raw snapshots"
            ram = (C.c_ubyte * (4 * 1024 * 1024))()
            assert bridge.rb_memory_size(session, SYSTEM_RAM) == len(ram)
            flash = imported.read_bytes() if imported else BLANK_FLASH
            assert bridge.rb_memory_size(session, 0) == len(flash)
            assert bridge.rb_write_memory(session, 0, flash, len(flash))
            for _ in range(15):
                assert bridge.rb_run(session)
            initial = measure(bridge, session, ram)
            assert initial[:5] == (MAGIC, seat, WAITING, 0xAA, 0xAA), initial[:8]
            assert initial[5] > 0 and initial[6:8] == (0, 0), initial[:8]
            expected_restored = len(PAYLOADS[1 - seat]) if imported else 0
            assert initial[9] == expected_restored, (seat, initial[9])
            snapshot(bridge, session, seat, False, bool(imported), None)
            if mode == "pair":
                assert local.is_socket(), local
                local.with_suffix(".ready").touch()
                wait_for_peer(peer.with_suffix(".ready"))
            elif mode == "alone":
                assert local.is_socket(), local
                check_rejected_datagrams(local, peer)
            else:
                assert not local.exists(), local

            for frame_index in range(600 if mode == "pair" else 90):
                assert bridge.rb_run(session)
                if frame_index % 5 != 4:
                    continue
                final = measure(bridge, session, ram)
                assert final[2] in (WAITING, PASSED), (seat, final[:8])
                if final[2] == PASSED:
                    break
            if mode != "pair":
                assert final[2] == WAITING and final[5] > initial[5] and final[6:8] == (0, 0), final[:8]
                return b""
            assert final[2] == PASSED and final[6] >= 1, (seat, final[:8])
            payload = final[8][:final[7]]
            assert payload == PAYLOADS[1 - seat], (seat, payload.hex())
            for _ in range(3):
                assert bridge.rb_run(session)
            snapshot(bridge, session, seat, True, False, frames / f"seat-{seat + 1}.ppm" if frames else None)
            saved = C.create_string_buffer(len(flash))
            assert bridge.rb_read_memory(session, 0, saved, len(saved))
            record = b"DSIR" + bytes((seat, len(payload))) + payload
            assert saved.raw == flash[:FLASH_ADDRESS] + record + flash[FLASH_ADDRESS + len(record):], (
                seat, saved.raw[FLASH_ADDRESS:FLASH_ADDRESS + len(record)].hex()
            )
            (work / "verified.sav").write_bytes(saved.raw)
            return payload
        finally:
            bridge.rb_destroy(session)
    finally:
        for key, value in environment.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


def verify(work, core, roms, frames):
    bridge_path = CARTRIDGE["build_bridge"](work)
    with ProcessPoolExecutor(max_workers=2, mp_context=multiprocessing.get_context("spawn")) as workers:
        for mode in ("unconfigured", "alone"):
            room = work / mode
            room.mkdir(mode=0o700)
            assert workers.submit(run_seat, bridge_path, core, roms[0], room, 0, mode).result() == b""
        print("PASS no IR echo in unconfigured or isolated emulation; foreign and oversized datagrams were ignored")

        room = work / "pair"
        room.mkdir(mode=0o700)
        results = [workers.submit(run_seat, bridge_path, core, rom, room, seat, "pair", frames)
                   for seat, rom in enumerate(roms)]
        received = tuple(result.result() for result in results)
        assert received == PAYLOADS[::-1]
        assert all(not (room / str(seat)).exists() for seat in range(2))
        print(f"PASS DS Slot-1 IR exchanged {len(received[1])} and {len(received[0])} exact payload bytes across two guests")

        reopened = work / "reopened"
        reopened.mkdir(mode=0o700)
        imported = [workers.submit(run_seat, bridge_path, core, rom, reopened, seat, "unconfigured",
                                   imported=room / f"seat-{seat}" / "verified.sav")
                    for seat, rom in enumerate(roms)]
        assert all(result.result() == b"" for result in imported)
        print("PASS both guests wrote the exchange to cartridge flash and recognized it on cold boot")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=ROOT / "Cores" / os.uname().machine
                        / "melondsds_unified_libretro.dylib")
    parser.add_argument("--rom-dir", type=Path, help="use an already-built original fixture pair")
    parser.add_argument("--output", type=Path, help="build both original fixture ROMs without running them")
    parser.add_argument("--frames", type=Path, help="export the two verified PASS screens as PPM images")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="hhdsir-", dir="/tmp") as temporary:
        work = Path(temporary)
        if args.output:
            for rom in build_roms(work, args.output):
                print(rom.resolve())
            return
        core = args.core.resolve()
        assert core.is_file(), core
        roms = (tuple(args.rom_dir.resolve() / f"DS-Infrared-{name}.nds" for name in ("A", "B"))
                if args.rom_dir else build_roms(work, work / "roms"))
        if args.frames:
            args.frames.mkdir(parents=True, exist_ok=True)
        verify(work, core, roms, args.frames)


if __name__ == "__main__":
    main()

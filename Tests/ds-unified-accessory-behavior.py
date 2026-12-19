#!/usr/bin/env python3
"""Compare solo DS state and a fixed guest input trace across the accessory merge."""

import argparse
import ctypes as C
import hashlib
import os
from pathlib import Path
import runpy
import struct
import tempfile


TESTS = Path(__file__).resolve().parent
RTC = runpy.run_path(str(TESTS / "ds-rtc-behavior.py"))
TRACE = (0,) * 4 + (1 << 8,) * 8 + (0,) * 12
RAM_REPORT = RTC["REPORT_ADDRESS"] - RTC["RAM_BASE"]
RAM_SIZE = 4 * 1024 * 1024


class Accessories(C.Structure):
    _fields_ = [("local_link", C.c_bool), ("download_play", C.c_bool), ("infrared", C.c_bool)]


def describe(bridge, path):
    support = bridge.rb_probe_ds_accessories(os.fsencode(path))
    return support.local_link, support.download_play, support.infrared


def open_session(bridge, core, rom, directory, scale, interpreter):
    system, saves = directory / "system", directory / "saves"
    system.mkdir(parents=True)
    saves.mkdir()
    error = C.create_string_buffer(1024)
    source, cart, firmware, battery = (os.fsencode(path) for path in (core, rom, system, saves))
    session = bridge.rb_create_ds_with_options(source, cart, None, None, firmware, battery, interpreter, scale,
                                               None, None, error, len(error))
    assert session, error.value.decode(errors="replace")
    assert bridge.rb_set_ds_host_clock(session, False)
    RTC["run"](bridge, session, 12)
    return session


def capture(bridge, session):
    size = bridge.rb_state_size(session)
    assert size > RAM_SIZE
    state = C.create_string_buffer(size)
    assert bridge.rb_save_state(session, state, len(state))
    return state


def trace(bridge, session, scale, state):
    assert bridge.rb_load_state(session, state, len(state)), bridge.rb_error(session)
    ram = C.create_string_buffer(RAM_SIZE)
    hashes, reports = [], []
    for buttons in TRACE:
        bridge.rb_set_input(session, buttons, 0, 0, False)
        assert bridge.rb_run(session), bridge.rb_error(session)
        frame = bridge.rb_frame(session)
        assert frame.pixels and (frame.width, frame.height) == (256 * scale, 384 * scale)
        hashes.append(hashlib.sha256(C.string_at(frame.pixels, frame.height * frame.stride)).hexdigest())
        assert bridge.rb_read_memory(session, 2, ram, len(ram))
        reports.append(struct.unpack_from("<8sIII", ram, RAM_REPORT))
    assert len(set(hashes)) > 1, "the guest must visibly respond to the fixed input"
    assert all(report[2] == 0x31435452 for report in reports), "the RTC guest must keep executing"
    assert reports[0][3] == 0 and reports[-1][3] == 0x4008800C, "the guest must observe the A key"
    return hashes, reports


def verify_mode(bridge, work, rom, previous, unified, scale, interpreter):
    mode = f"{scale}x-{'interpreter' if interpreter else 'default'}"
    old = open_session(bridge, previous, rom, work / f"{mode}-old", scale, interpreter)
    try:
        prior_state = capture(bridge, old)
        prior_trace = trace(bridge, old, scale, prior_state)
    finally:
        bridge.rb_destroy(old)

    new = open_session(bridge, unified, rom, work / f"{mode}-new", scale, interpreter)
    try:
        new_state = capture(bridge, new)
        restored_prior = trace(bridge, new, scale, prior_state)
        assert restored_prior == prior_trace, f"{mode}: previous snapshot/input trace diverged"
        new_trace = trace(bridge, new, scale, new_state)
    finally:
        bridge.rb_destroy(new)

    old = open_session(bridge, previous, rom, work / f"{mode}-old-again", scale, interpreter)
    try:
        restored_new = trace(bridge, old, scale, new_state)
        assert restored_new == new_trace, f"{mode}: new snapshot/input trace diverged"
    finally:
        bridge.rb_destroy(old)
    print(f"PASS {mode}: raw state in both directions, {len(TRACE)} matching input frames and guest RTC reports",
          flush=True)


def main(previous, unified):
    with tempfile.TemporaryDirectory(prefix="handheld-ds-unified-state-") as temporary:
        work = Path(temporary)
        bridge = RTC["make_bridge"](work)
        bridge.rb_probe_ds_accessories.argtypes = [C.c_char_p]
        bridge.rb_probe_ds_accessories.restype = Accessories
        bridge.rb_create_ds_with_options.argtypes = ([C.c_char_p] * 6 + [C.c_bool, C.c_uint]
                                                    + [C.c_char_p] * 2 + [C.c_void_p, C.c_size_t])
        bridge.rb_create_ds_with_options.restype = C.c_void_p
        assert describe(bridge, previous) == (False, False, False), previous
        assert describe(bridge, unified) == (True, True, True), unified
        assert describe(bridge, work / "missing.dylib") == (False, False, False)
        rom = RTC["make_fixture"](work)
        for scale in (1, 2, 3, 4):
            for interpreter in (False, True):
                verify_mode(bridge, work, rom, previous, unified, scale, interpreter)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("unified", type=Path)
    args = parser.parse_args()
    main(args.previous.resolve(), args.unified.resolve())

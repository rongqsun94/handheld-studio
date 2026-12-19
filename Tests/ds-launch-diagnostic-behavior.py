#!/usr/bin/env python3
"""Verify structured DS launch diagnostics with original guests and isolated sockets."""

import argparse
import ctypes as C
import errno
from enum import IntEnum
import os
from pathlib import Path
import runpy
import socket
import tempfile
from unittest.mock import patch


TESTS = Path(__file__).resolve().parent
CORES = TESTS.parent / "Cores" / os.uname().machine
DOWNLOAD = runpy.run_path(str(TESTS / "build-ds-download-play-fixture.py"))
SECURE = runpy.run_path(str(TESTS / "ds-encrypted-boot-behavior.py"))
CARTRIDGE = DOWNLOAD["CARTRIDGE"]


class Reason(IntEnum):
    NONE = 0
    MISSING_PATHS = 1
    SESSION_BUSY = 2
    CORE_OPEN_FAILED = 4
    CONTENT_READ_FAILED = 5
    SECURE_AREA_NEEDS_BIOS = 7
    SECURE_AREA_UNREADABLE = 8
    DOWNLOAD_PLAY_UNAVAILABLE = 9
    DOWNLOAD_PLAY_BOOT_FAILED = 10
    SLOT2_CARTRIDGE_REQUIRED = 11
    SLOT2_WRITABLE_UNAVAILABLE = 13
    DNS_INVALID = 14
    DNS_REQUIRES_SOLO = 15
    LANGUAGE_INVALID = 17
    RESOLUTION_INVALID = 19
    RESOLUTION_REQUIRES_NATIVE = 20
    OPENGL_BUILD_UNAVAILABLE = 21
    OPENGL_CORE_UNAVAILABLE = 22
    WIFI_CORE_UNAVAILABLE = 24
    WIFI_ENDPOINTS_INVALID = 25
    WIFI_ROOM_INVALID = 26
    WIFI_BIND_FAILED = 28
    INFRARED_CORE_UNAVAILABLE = 31
    INFRARED_ENDPOINT_UNAVAILABLE = 32


class Diagnostic(C.Structure):
    _fields_ = [("reason", C.c_uint), ("system_error", C.c_int), ("resolution", C.c_uint)]


def bindings(bridge):
    launch = [C.c_char_p] * 6 + [C.c_bool, C.c_uint, C.c_char_p, C.c_char_p]
    transfer = [C.c_char_p] * 4 + [C.c_bool, C.c_bool, C.c_char_p]
    text = [C.c_void_p, C.c_size_t]
    typed = [C.POINTER(Diagnostic), *text]
    for name, args, result in (
        ("create_ds_with_diagnostic", launch + typed, C.c_void_p),
        ("create_ds_with_options", launch + text, C.c_void_p),
        ("create_ds_transfer_with_diagnostic", transfer + typed, C.c_void_p),
        ("create_ds_transfer_with_language", transfer + text, C.c_void_p),
        ("check_ds_infrared_endpoint", [C.c_char_p, C.POINTER(Diagnostic)], C.c_bool),
        ("frame_sequence", [C.c_void_p], C.c_uint64),
    ):
        function = getattr(bridge, "rb_" + name)
        function.argtypes, function.restype = args, result
    return bridge


def verify_launches(bridge, core, stock, work):
    fixture = work / "download"
    DOWNLOAD["build"](fixture)
    rom = os.fsencode(fixture / "host-probe.nds")
    system, saves = work / "system", work / "saves"
    system.mkdir()
    saves.mkdir()
    args = [os.fsencode(path) for path in (core, fixture / "host-probe.nds", system, saves)]
    standard = [*args[:2], None, None, *args[2:], True, 1, None, None]
    stock_core = os.fsencode(stock)
    launch = bridge.rb_create_ds_with_diagnostic

    def check(reason, *, changes=None, system_error=0, scale=1, api=launch, values=standard, legacy=None):
        inputs = list(values)
        for index, value in (changes or {}).items():
            inputs[index] = value
        diagnostic = Diagnostic(999, 999, 999)
        session = api(*inputs, C.byref(diagnostic), None, 0)
        if session:
            bridge.rb_destroy(session)
        assert not session, reason
        actual = diagnostic.reason, diagnostic.system_error, diagnostic.resolution
        assert actual == (reason, system_error, scale), (reason, actual)
        if legacy:
            api_legacy, phrase = legacy
            text = C.create_string_buffer(512)
            session = api_legacy(*inputs, text, len(text))
            if session:
                bridge.rb_destroy(session)
            assert not session and phrase in text.value.decode(), (reason, text.value)

    check(Reason.MISSING_PATHS, changes={0: None})
    check(Reason.CORE_OPEN_FAILED, changes={0: os.fsencode(work / "missing.dylib")})
    check(Reason.CONTENT_READ_FAILED, changes={1: os.fsencode(work / "missing.nds")}, system_error=errno.ENOENT)
    empty_rom = work / "empty.nds"
    empty_rom.touch()
    check(Reason.CONTENT_READ_FAILED, changes={1: os.fsencode(empty_rom)},
          legacy=(bridge.rb_create_ds_with_options, "The game file must be a nonempty regular file."))
    check(Reason.CONTENT_READ_FAILED, changes={2: os.fsencode(work / "missing.gba")}, system_error=errno.ENOENT,
          legacy=(bridge.rb_create_ds_with_options, "Could not open the game file:"))
    partial_slot2 = work / "partial.gba"
    partial_slot2.write_bytes(b"\0")
    # Rejection happens before the native pair loads, after the primary and secondary mappings exist.
    check(Reason.CONTENT_READ_FAILED, changes={2: os.fsencode(partial_slot2), 3: os.fsencode(work / "missing.sav")},
          system_error=errno.ENOENT, legacy=(bridge.rb_create_ds_with_options, "Could not open the game file:"))
    check(Reason.SLOT2_CARTRIDGE_REQUIRED, changes={3: b"working.sav"})
    check(Reason.SLOT2_WRITABLE_UNAVAILABLE, changes={0: stock_core, 2: b"slot-2.gba", 3: b"working.sav"})
    check(Reason.OPENGL_CORE_UNAVAILABLE, changes={0: stock_core, 7: 3}, scale=3)
    check(Reason.RESOLUTION_INVALID, changes={7: 5}, scale=5)
    check(Reason.LANGUAGE_INVALID, changes={9: b"invalid"})
    for address in (b"0.0.0.0", b"255.255.255.255", b"::1"):
        check(Reason.DNS_INVALID, changes={8: address},
              legacy=(bridge.rb_create_ds_with_options, "请输入有效的 IPv4 DNS 地址。"))

    transfer = [args[0], os.fsencode(fixture / "slot1-probe.nds"), *args[2:], True, True, None]
    transfer_api = bridge.rb_create_ds_transfer_with_diagnostic
    check(Reason.DOWNLOAD_PLAY_BOOT_FAILED, values=transfer, api=transfer_api,
          legacy=(bridge.rb_create_ds_transfer_with_language, "Download Play requires"))
    check(Reason.DOWNLOAD_PLAY_UNAVAILABLE, changes={0: stock_core}, values=transfer, api=transfer_api)
    check(Reason.LANGUAGE_INVALID, changes={6: b"invalid"}, values=transfer, api=transfer_api)
    diagnostic = Diagnostic(999, 999, 999)
    text = C.create_string_buffer(b"stale text", 512)
    session = launch(*standard, C.byref(diagnostic), text, len(text))
    assert session, text.value
    try:
        assert not text.value and (diagnostic.reason, diagnostic.system_error, diagnostic.resolution) == (0, 0, 1)
        assert bridge.rb_run(session), bridge.rb_error(session)
        first_frame = bridge.rb_frame_sequence(session)
        assert first_frame > 0, "The first DS session did not produce a frame"
        check(Reason.SESSION_BUSY, legacy=(bridge.rb_create_ds_with_options, "Another emulation session"))
        assert bridge.rb_run(session), bridge.rb_error(session)
        assert bridge.rb_frame_sequence(session) > first_frame, "The DS session stopped after the rejected launch"
    finally:
        bridge.rb_destroy(session)

    reopened = launch(*standard, C.byref(diagnostic), text, len(text))
    assert reopened, text.value
    try:
        assert bridge.rb_run(reopened), bridge.rb_error(reopened)
        assert bridge.rb_frame_sequence(reopened) > 0, "The reopened DS session did not produce a frame"
    finally:
        bridge.rb_destroy(reopened)

    encrypted = work / "encrypted.nds"
    corrupt = work / "corrupt.nds"
    SECURE["make_cartridge"](encrypted, "IRBJ", bytes.fromhex("feffffea"))
    SECURE["corrupt_cart"](encrypted, corrupt)
    native = work / "synthetic-native"
    SECURE["synthetic_system_files"](native)
    for scale in (1, 3):
        check(Reason.SECURE_AREA_NEEDS_BIOS, changes={1: os.fsencode(encrypted), 7: scale}, scale=scale)
        check(Reason.SECURE_AREA_UNREADABLE, changes={1: os.fsencode(corrupt), 4: os.fsencode(native), 7: scale}, scale=scale)

    room = work / "private"
    room.mkdir(mode=0o700)
    public = work / "public"
    public.mkdir(mode=0o755)
    local, peer = room / "seat1.sock", room / "seat2.sock"
    wifi = {"HANDHELD_DS_WIFI_LOCAL": str(local), "HANDHELD_DS_WIFI_PEER": str(peer), "HANDHELD_DS_PLAYER": "1"}
    with patch.dict(os.environ, wifi):
        check(Reason.RESOLUTION_REQUIRES_NATIVE, changes={7: 3}, scale=3)
        check(Reason.WIFI_CORE_UNAVAILABLE, changes={0: stock_core})
        check(Reason.DNS_REQUIRES_SOLO, changes={8: b"1.1.1.1"})
        assert not local.exists(), "the failed DNS launch must release its local endpoint"
        with patch.dict(os.environ, HANDHELD_DS_WIFI_PEER=str(local)):
            check(Reason.WIFI_ENDPOINTS_INVALID)
        with patch.dict(os.environ, HANDHELD_DS_WIFI_PEER=str(public / "seat2.sock")):
            check(Reason.WIFI_ROOM_INVALID)
        with patch.dict(os.environ, HANDHELD_DS_WIFI_LOCAL=str(public / "seat1.sock"),
                        HANDHELD_DS_WIFI_PEER=str(public / "seat2.sock")):
            check(Reason.WIFI_ROOM_INVALID)
        missing = work / "missing-room"
        with patch.dict(os.environ, HANDHELD_DS_WIFI_LOCAL=str(missing / "seat1.sock"),
                        HANDHELD_DS_WIFI_PEER=str(missing / "seat2.sock")):
            check(Reason.WIFI_ROOM_INVALID, system_error=errno.ENOENT)
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as occupied:
            occupied.bind(str(local))
            check(Reason.WIFI_BIND_FAILED, system_error=errno.EADDRINUSE)
            assert local.is_socket(), "failed bind clobbered another socket"

    with patch.dict(os.environ, HANDHELD_DS_IR_LOCAL=str(local), HANDHELD_DS_IR_PEER=str(peer)):
        check(Reason.INFRARED_CORE_UNAVAILABLE, changes={0: stock_core})
    assert bridge.rb_check_ds_infrared_endpoint(os.fsencode(local), C.byref(diagnostic))
    assert (diagnostic.reason, diagnostic.system_error, diagnostic.resolution) == (0, 0, 0)
    assert not bridge.rb_check_ds_infrared_endpoint(os.fsencode(peer), C.byref(diagnostic))
    assert (diagnostic.reason, diagnostic.system_error) == (Reason.INFRARED_ENDPOINT_UNAVAILABLE, errno.ENOENT)
    assert not bridge.rb_check_ds_infrared_endpoint(rom, C.byref(diagnostic))
    assert (diagnostic.reason, diagnostic.system_error) == (Reason.INFRARED_ENDPOINT_UNAVAILABLE, errno.ENOTSOCK)

    software = bindings(CARTRIDGE["bridge_at"](work))
    high_resolution = standard.copy()
    high_resolution[7] = 3
    check(Reason.OPENGL_BUILD_UNAVAILABLE, values=high_resolution,
          api=software.rb_create_ds_with_diagnostic, scale=3)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core", type=Path, default=CORES / "melondsds_unified_libretro.dylib")
    parser.add_argument("--stock", type=Path, default=CORES / "melondsds_libretro.dylib")
    cli = parser.parse_args()
    initial = {key: value for key, value in os.environ.items() if not key.startswith("HANDHELD_DS_")}
    with patch.dict(os.environ, initial, clear=True), tempfile.TemporaryDirectory(prefix="hhs-ds-diag-", dir="/tmp") as scratch:
        work = Path(scratch)
        bridge = bindings(SECURE["build_bridge"](work))
        verify_launches(bridge, cli.core.resolve(), cli.stock.resolve(), work)
    print("PASS DS diagnostic reason, errno and scale without a text buffer; legacy messages and cleanup preserved")
    print("PASS a rejected second DS session leaves the first running and teardown allows a fresh session")

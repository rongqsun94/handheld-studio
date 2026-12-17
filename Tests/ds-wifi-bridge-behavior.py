#!/usr/bin/env python3
"""Exercise same-Mac DS local Wi-Fi and peer shutdown through RetroBridge."""

import ctypes as C
import hashlib
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
PROBE = runpy.run_path(str(Path(__file__).with_name("ds-cartridge-behavior.py")))
SAMPLE_SHA256 = "4a660303a389cd6df711685ad772a9395f2fe61dd2ecbcc3998183836f0899be"
SAMPLE_FONT_OFFSET = 0xFFDC


class Frame(C.Structure):
    _fields_ = [("pixels", C.c_void_p), ("width", C.c_uint), ("height", C.c_uint),
                ("stride", C.c_size_t), ("sequence", C.c_uint64)]


def read_console(frame, sample):
    # Decode the displayed 8×8 glyphs using the pinned sample's own embedded console font.
    font = sample.read_bytes()[SAMPLE_FONT_OFFSET:SAMPLE_FONT_OFFSET + 127 * 8]
    glyphs = {font[code * 8:(code + 1) * 8]: chr(code) for code in range(32, 127)}
    pixels = C.string_at(frame.pixels, frame.stride * frame.height)

    def read_glyph(x, y):
        mask = bytes(sum((pixels[row * frame.stride + (x + bit) * 4] > 70) << bit for bit in range(8))
                     for row in range(y, y + 8))
        return glyphs.get(mask, "?")

    return "\n".join("".join(read_glyph(x, y) for x in range(0, frame.width, 8)).rstrip()
                     for y in range(0, frame.height, 8))


def player(work, core, sample, role, start_time):
    profile = work / f"player{role}"
    profile.mkdir()
    bridge = PROBE["configure_bridge"](C.CDLL(str(work / "bridge.dylib")))
    bridge.rb_set_input.argtypes = (C.c_void_p, C.c_uint16, C.c_int16, C.c_int16, C.c_bool)
    bridge.rb_frame.argtypes, bridge.rb_frame.restype = (C.c_void_p,), Frame
    bridge.rb_error.argtypes, bridge.rb_error.restype = (C.c_void_p,), C.c_char_p
    bridge.rb_snapshots_supported.argtypes, bridge.rb_snapshots_supported.restype = (C.c_void_p,), C.c_bool
    session, error = PROBE["start"](bridge, core, sample, profile)
    assert session, error
    try:
        assert not bridge.rb_snapshots_supported(session)
        # Libretro RetroPad bits for X, Y, A, Select, Down, Up.
        keys = {95: 9, 420: 2, 500: 5, 545: 4} if role == 1 else {145: 1, 310: 8, 460: 9}
        end = 575 if role == 1 else 605
        for index in range(end):
            delay = start_time + index / 60 - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            buttons = sum(1 << key for frame, key in keys.items() if frame <= index < frame + 4)
            bridge.rb_set_input(session, buttons, 0, 0, False)
            assert bridge.rb_run(session), bridge.rb_error(session).decode()
            if index == (480 if role == 1 else end - 1):
                (work / f"player{role}.txt").write_text(read_console(bridge.rb_frame(session), sample))
        if role == 2:
            assert not (work / "wifi1.sock").exists(), "the client must reach its last frame after the host exits"
    finally:
        bridge.rb_destroy(session)


def verify_text(work):
    host = (work / "player1.txt").read_text().splitlines()
    client = (work / "player2.txt").read_text().splitlines()
    assert "W: MAC: 0:8:bf:48:53:1" in host and "1 (2) 0800:48BF:0253" in host, host
    assert "Client 1 (17): This is a message" in host, host
    for line in ("Connected to host!", "Host (12): Host message", "Host (20): Another host message"):
        assert line in client, client


def main(sample, core):
    assert hashlib.sha256(sample.read_bytes()).hexdigest() == SAMPLE_SHA256, "unexpected CC0 mptest ROM bytes"
    assert core.is_file(), core
    with tempfile.TemporaryDirectory(prefix="hhs-ds-wifi-", dir="/tmp") as directory:
        work = Path(directory)
        PROBE["build_bridge"](work)
        start_time = time.monotonic() + 1
        players = []
        try:
            for role in (1, 2):
                environment = dict(os.environ, HANDHELD_DS_PLAYER=str(role),
                                   HANDHELD_DS_WIFI_LOCAL=str(work / f"wifi{role}.sock"),
                                   HANDHELD_DS_WIFI_PEER=str(work / f"wifi{3 - role}.sock"))
                players.append(subprocess.Popen([sys.executable, __file__, "--player", str(work), str(core),
                                                 str(sample), str(role), str(start_time)], env=environment))
            assert all(child.wait(timeout=25) == 0 for child in players), "DS multiplayer process failed"
        finally:
            for child in players:
                if child.poll() is None:
                    child.kill()
                    child.wait()
        assert not list(work.glob("wifi*.sock")), "stale local Wi-Fi socket after disconnect"
        verify_text(work)
    print("PASS CC0 mptest: two-way DS Wi-Fi messages, host disconnect, socket cleanup")


if __name__ == "__main__":
    if sys.argv[1:2] == ["--player"]:
        _, _, directory, core, sample, role, start_time = sys.argv
        player(Path(directory), Path(core), Path(sample), int(role), float(start_time))
    elif 2 <= len(sys.argv) <= 3:
        default_core = ROOT / "Cores" / os.uname().machine / "melondsds_infrared_libretro.dylib"
        main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve() if len(sys.argv) == 3 else default_core)
    else:
        sys.exit("Usage: python3 Tests/ds-wifi-bridge-behavior.py MPTEST.nds [DS_LINK_CORE.dylib]")

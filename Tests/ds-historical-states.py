#!/usr/bin/env python3
"""Prove portable melonDS states on two sets of native Clock and OpenGL cores."""

import argparse
from contextlib import contextmanager
import ctypes as C
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import runpy
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
FRAME_COUNT = 42
REPLAY_BUTTONS = {5: 1 << 5, 30: 1 << 4}


class Audio(C.Structure):
    _fields_ = [("samples", C.c_void_p), ("frames", C.c_size_t), ("sample_rate", C.c_double)]


@dataclass(frozen=True)
class MediaFrame:
    pixels: bytes
    pcm: bytes
    stereo_frames: int
    sample_rate: float
    audible: bool


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def open_bridge(scratch):
    rtc = runpy.run_path(str(ROOT / "Tests/ds-rtc-behavior.py"))
    bridge = rtc["make_bridge"](scratch)
    bridge.rb_create_ds.argtypes = [C.c_char_p] * 6 + [C.c_bool, C.c_void_p, C.c_size_t]
    bridge.rb_create_ds.restype = C.c_void_p
    bridge.rb_audio.argtypes = [C.c_void_p]
    bridge.rb_audio.restype = Audio
    return bridge


@contextmanager
def open_game(bridge, core, rom, scale, interpreter, scratch):
    with tempfile.TemporaryDirectory(prefix="profile-", dir=scratch) as directory:
        system = Path(directory) / "system"
        saves = Path(directory) / "saves"
        system.mkdir()
        saves.mkdir()
        error = C.create_string_buffer(1024)
        paths = (os.fsencode(core), os.fsencode(rom), None, None, os.fsencode(system), os.fsencode(saves))
        if scale == 1:
            session = bridge.rb_create_ds(*paths, interpreter, error, len(error))
        else:
            session = bridge.rb_create_ds_high_resolution(*paths, interpreter, scale, error, len(error))
        require(session, f"Could not start {core.name} at {scale}x: {error.value.decode(errors='replace')}")
        try:
            require(bridge.rb_set_ds_host_clock(session, False), "The guest clock could not be fixed.")
            yield session
        finally:
            bridge.rb_destroy(session)


def advance(bridge, session, count, buttons=0):
    bridge.rb_set_input(session, buttons, 0, 0, False)
    for _ in range(count):
        require(bridge.rb_run(session), bridge.rb_error(session))


def capture_state(bridge, session):
    size = bridge.rb_state_size(session)
    require(size > 0, "The core did not advertise a save state.")
    checkpoint = C.create_string_buffer(size)
    require(bridge.rb_save_state(session, checkpoint, size), "The core could not write its save state.")
    return checkpoint


def capture_media(bridge, session, scale):
    frame = bridge.rb_frame(session)
    require(frame.pixels and frame.sequence and (frame.width, frame.height) == (256 * scale, 384 * scale),
            "The core did not deliver a frame at the requested resolution.")
    row_size = frame.width * 4
    require(frame.stride >= row_size, "The video stride cannot contain all presented pixels.")
    pixels = hashlib.sha256()
    if frame.stride == row_size:
        pixels.update(C.string_at(frame.pixels, row_size * frame.height))
    else:
        for row in range(frame.height):
            pixels.update(C.string_at(frame.pixels + row * frame.stride, row_size))
    audio = bridge.rb_audio(session)
    require(not audio.frames or audio.samples, "The core advertised audio samples without a buffer.")
    pcm = C.string_at(audio.samples, audio.frames * 4) if audio.frames else b""
    return MediaFrame(pixels.digest(), hashlib.sha256(pcm).digest(), audio.frames, audio.sample_rate, any(pcm))


def replay(bridge, session, scale):
    for index in range(FRAME_COUNT):
        advance(bridge, session, 1, REPLAY_BUTTONS.get(index, 0))
        yield capture_media(bridge, session, scale)


def verify_direction(bridge, source, target, rom, scale, interpreter, scratch, direction):
    with open_game(bridge, source, rom, scale, interpreter, scratch) as session:
        advance(bridge, session, 45)
        advance(bridge, session, 5, 1 << 3)  # START opens the Quina menu.
        advance(bridge, session, 10)
        checkpoint = capture_state(bridge, session)
    # Compare cold restores from the same bytes so live host audio history cannot affect the reference.
    with open_game(bridge, source, rom, scale, interpreter, scratch) as session:
        require(bridge.rb_load_state(session, checkpoint, len(checkpoint)),
                f"{direction}, {scale}x, interpreter={interpreter}: source core rejected its own state.")
        reference = list(replay(bridge, session, scale))
    require(reference[4].pixels != reference[13].pixels, "Quina did not visibly react to directional input.")
    require(any(frame.audible for frame in reference), "Quina did not produce audible PCM.")

    with open_game(bridge, target, rom, scale, interpreter, scratch) as session:
        require(bridge.rb_load_state(session, checkpoint, len(checkpoint)),
                f"{direction}, {scale}x, interpreter={interpreter}: fresh core rejected {len(checkpoint)} bytes.")
        for number, (expected, actual) in enumerate(zip(reference, replay(bridge, session, scale), strict=True), 1):
            require(actual == expected,
                    f"{direction}, {scale}x, interpreter={interpreter}: frame {number} differs "
                    f"(pixels={actual.pixels == expected.pixels}, PCM={actual.pcm == expected.pcm}, "
                    f"stereoFrames={actual.stereo_frames}/{expected.stereo_frames}, "
                    f"sampleRate={actual.sample_rate}/{expected.sample_rate}).")
    cases = {
        "direction": direction,
        "scale": scale,
        "interpreterRequested": interpreter,
        "stateBytes": len(checkpoint),
        "stateSHA256": hashlib.sha256(checkpoint).hexdigest(),
        "frames": len(reference),
        "stereoFrames": sum(frame.stereo_frames for frame in reference),
        "rgbaDigest": hashlib.sha256(b"".join(frame.pixels for frame in reference)).hexdigest(),
        "pcmDigest": hashlib.sha256(b"".join(frame.pcm for frame in reference)).hexdigest(),
    }
    print(f"PASS {direction} {scale}x interpreter={interpreter}: {cases['stateBytes']} bytes, "
          f"{cases['frames']} exact RGBA frames and {cases['stereoFrames']} exact stereo frames", flush=True)
    return cases


def file_digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def playable_file(value):
    path = Path(value).expanduser()
    if not path.is_file():
        raise argparse.ArgumentTypeError(f"File unavailable: {path}")
    return path.resolve()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("old-clock", "old-opengl", "new-clock", "new-opengl"):
        parser.add_argument(f"--{flag}", type=playable_file, required=True)
    parser.add_argument("--rom", type=playable_file, default=str(ROOT / ".build/fixtures/quina.nds"),
                        help="path to the Quina v1.0 guest")
    parser.add_argument("--report", type=Path, help="save the matrix and SHA-256 receipts as JSON")
    args = parser.parse_args()
    os.environ["TZ"] = "UTC"
    time.tzset()
    binaries = {"oldClock": args.old_clock, "oldOpenGL": args.old_opengl,
                "newClock": args.new_clock, "newOpenGL": args.new_opengl}
    report = {
        "schemaVersion": 1,
        "reference": "fresh-source-restore",
        "romSHA256": file_digest(args.rom),
        "coreSHA256": {role: file_digest(path) for role, path in binaries.items()},
        "cases": [],
    }
    with tempfile.TemporaryDirectory(prefix="handheld-melonds-states-") as temporary:
        scratch = Path(temporary)
        bridge = open_bridge(scratch)
        for scale in (1, 2, 3, 4):
            old, new = ((args.old_clock, args.new_clock) if scale == 1 else
                        (args.old_opengl, args.new_opengl))
            for interpreter in (False, True):
                for source, target, direction in ((old, new, "old-to-new"), (new, old, "new-to-old")):
                    report["cases"].append(verify_direction(bridge, source, target, args.rom, scale,
                                                            interpreter, scratch, direction))
    if args.report is not None:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()

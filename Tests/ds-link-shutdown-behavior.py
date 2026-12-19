#!/usr/bin/env python3
"""Run the signed desktop app in an isolated profile and verify both DS seats quit."""

import argparse
import json
import os
from pathlib import Path
import runpy
import shutil
import signal
import subprocess
import tempfile
import time
from urllib.parse import unquote, urlparse


ROOT = Path(__file__).resolve().parents[1]


def wait_for(description, condition, timeout=18):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = condition()
        if result:
            return result
        time.sleep(0.1)
    raise AssertionError(description)


def manifest(room, role):
    return json.loads((room / f"player{role}.json").read_text())


def room_for(owner):
    for room in Path("/tmp").glob("hhs-ds-??????"):
        try:
            if manifest(room, 1)["owner"] == owner:
                return room
        except (FileNotFoundError, json.JSONDecodeError):
            continue


def child_pids(owner, room):
    children = subprocess.run(["pgrep", "-P", str(owner)], capture_output=True, text=True, check=False)
    result = {}
    for child in children.stdout.split():
        command = subprocess.run(["ps", "-p", child, "-o", "command="], capture_output=True, text=True, check=False)
        for role in (1, 2):
            if f"--ds-link-player {room}/player{role}.json" in command.stdout:
                result[role] = int(child)
    return result


def already_saved(path, record):
    try:
        return path.read_bytes()[0x65400:0x65400 + len(record)] == record
    except FileNotFoundError:
        return False


def main(app):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    executable = app / "Contents/MacOS/HandheldStudio"
    fixture = runpy.run_path(str(ROOT / "Tests/ds-infrared-behavior.py"))
    with tempfile.TemporaryDirectory(prefix="handheld-ds-app-") as temporary:
        folder = Path(temporary)
        roms = fixture["build_roms"](folder, folder / "ROMs")
        environment = dict(os.environ, HANDHELD_DATA=str(folder / "Profile"))
        environment.pop("HANDHELD_CORES", None)
        with tempfile.TemporaryFile() as output:
            room = None
            studio = subprocess.Popen([executable, "--ds-link", *roms], cwd=folder, env=environment,
                                      stdout=output, stderr=output, start_new_session=True)
            try:
                room = wait_for("App did not create a DS room", lambda: room_for(studio.pid))
                wait_for("Both DS seats did not report ready",
                         lambda: all((room / f"ready{role}").is_file() for role in (1, 2)))
                pids = child_pids(studio.pid, room)
                assert set(pids) == {1, 2}, pids
                saves = [Path(unquote(urlparse(manifest(room, role)["saves"]).path)) / "Game.sav" for role in (1, 2)]
                assert saves[0] != saves[1]
                records = []
                for role, (seed, size) in enumerate(((0x93, 7), (0x4b, 184))):
                    payload = bytes((seed + 29 * index) & 255 for index in range(size))
                    records.append(b"DSIR" + bytes((role, size)) + payload)
                pairs = list(zip(saves, records))
                wait_for("IR guests did not exchange data and write their saves",
                         lambda: all(already_saved(path, record) for path, record in pairs))
                (room / "stop").touch()
                wait_for("DS owner did not remove the stopped room", lambda: not room.exists())
                wait_for("DS seat processes survived room shutdown", lambda: all(
                    subprocess.run(["ps", "-p", str(pid)], capture_output=True, check=False).returncode != 0
                    for pid in pids.values()
                ))
                assert all(already_saved(path, record) for path, record in pairs)
                print("PASS both signed DS app instances exchanged IR data, saved and exited after room shutdown")
            except BaseException:
                output.seek(0)
                print(output.read().decode(errors="replace"))
                raise
            finally:
                try:
                    os.killpg(studio.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    studio.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(studio.pid, signal.SIGKILL)
                    studio.wait(timeout=10)
                if room is not None:
                    shutil.rmtree(room, ignore_errors=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, nargs="?", default=ROOT / "dist/Handheld Studio.app")
    main(parser.parse_args().app.resolve())

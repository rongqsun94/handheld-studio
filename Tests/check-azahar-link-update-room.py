#!/usr/bin/env python3
"""Run both original 3DS guests in a private Azahar room without windows."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import platform
import secrets
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
FIXTURE = "Handheld 3DS Wireless Update Probe"


def prepare_profile(trial, role, installer, cia):
    child_environment = os.environ.copy()
    for variable, folder in (("XDG_DATA_HOME", "data"), ("XDG_CONFIG_HOME", "config"),
                             ("XDG_CACHE_HOME", "cache")):
        directory = trial / role / folder
        (directory / "azahar-emu").mkdir(parents=True)
        child_environment[variable] = str(directory)
    if cia is not None:
        log = trial / role / "install.log"
        with log.open("w") as output:
            subprocess.run([installer, "--install", cia], env=child_environment, stdout=output,
                           stderr=subprocess.STDOUT, check=True, timeout=18)
        if "Installed CIA successfully." not in log.read_text():
            raise RuntimeError(f"Azahar did not install {cia.name}. See {log}.")
    return Path(child_environment["XDG_DATA_HOME"]) / "azahar-emu"


def wait_for(process, log, message, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if message in log.read_text(errors="replace"):
            return
        if process.poll() is not None:
            break
        time.sleep(0.1)
    raise RuntimeError(f"Did not find {message!r} in {log}.")


def stop(process):
    if process.poll() is None:
        process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)


def verify(args):
    application = args.application.resolve(strict=True)
    installer = application / "Contents/MacOS/azahar"
    if (application.parent / "user").exists():
        raise ValueError("Choose a non-portable Azahar app so the test profiles stay independent.")
    rom = (args.fixtures / f"{FIXTURE}.cci").resolve(strict=True)
    cia = (args.fixtures / f"{FIXTURE} 1.0.{args.revision}.cia").resolve(strict=True) if args.revision else None
    runner = args.runner.resolve(strict=True)
    room_binary = args.room.resolve(strict=True)
    trial = Path(tempfile.mkdtemp(prefix="isolated-room-", dir=args.fixtures.resolve()))
    print(f"Evidence {trial}", flush=True)
    with ThreadPoolExecutor(2) as executor:
        host, client = executor.map(lambda role: prepare_profile(trial, role, installer, cia), ("Host", "Client"))
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = str(reservation.getsockname()[1])

    password = secrets.token_hex(16)
    room_log = trial / "room.log"
    with room_log.open("w") as output:
        room = subprocess.Popen([room_binary, "--room-name", "Original 3DS fixture",
                                 "--preferred-app", FIXTURE, "--port", port, "--max_members", "2",
                                 "--password", password], stdin=subprocess.PIPE,
                                stdout=output, stderr=subprocess.STDOUT)

    guests = []

    def launch(role, profile):
        log = trial / f"{role}.console.log"
        with log.open("w") as output:
            process = subprocess.Popen([runner, rom, profile, port, password, role[0]],
                                       stdout=output, stderr=subprocess.STDOUT)
        guests.append(process)
        return process, log

    version = f"1.0.{args.revision}"
    try:
        wait_for(room, room_log, "Room is open.", 5)
        first, host_log = launch("Host", host)
        wait_for(first, host_log, "Created UDS host network", 8)
        second, client_log = launch("Client", client)
        wait_for(second, client_log, f"Client received {version} from host", 9)
        wait_for(first, host_log, f"Host received {version} from client", 5)
        for log, word, node in ((host_log, 0x2000 + args.revision, 2), (client_log, 0x1000 + args.revision, 1)):
            contents = log.read_text()
            if f"Running UDS program {version}" not in contents or f"Verified 16 bytes, word {word:04x}, node {node}" not in contents:
                raise RuntimeError(f"Incorrect version or message in {log}.")
            print(f"{log.stem}: {version}, verified 16 bytes with word {word:04x} from node {node}")
    finally:
        for guest in guests:
            stop(guest)
        room.stdin.close()
        try:
            room.wait(timeout=5)
        except subprocess.TimeoutExpired:
            stop(room)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runner", type=Path, required=True, help="Compiled azahar_link_update_runner.")
    parser.add_argument("--fixtures", type=Path, default=ROOT / ".build/azahar-link-update-fixture")
    parser.add_argument("--application", type=Path, default=ROOT / "dist/Engines/Azahar UDS.app")
    parser.add_argument("--room", type=Path, default=ROOT / "Cores" / platform.machine() / "azahar-local-room")
    parser.add_argument("--revision", type=int, choices=(0, 1, 2), default=2)
    verify(parser.parse_args())

#!/usr/bin/env python3
"""Verify two real Switch guest boots and exchanges in an isolated Eden room."""
import argparse
from pathlib import Path
import resource
import runpy
import secrets
import shutil
import socket
import subprocess
import tempfile
import time


TESTS = Path(__file__).resolve().parent
FIXTURE = runpy.run_path(str(TESTS / "switch-ldn-content-probe.py"))
ROOT = FIXTURE["ROOT"]
TITLE = FIXTURE["TITLE"]
MOD = FIXTURE["DLC"]["MOD_TEST"]
BASE_ID = int(FIXTURE["BASE_ID"], 16)


def logs(path):
    return path.read_text(errors="replace")


def wait_for_message(process, capture, message, timeout):
    deadline = time.monotonic() + timeout
    while True:
        if capture.is_file() and message in logs(capture):
            return
        if process.poll() is not None or time.monotonic() >= deadline:
            raise RuntimeError(f"Missing {message!r}: {capture}")
        time.sleep(0.05)


def configure(trial, fixture, role, *, patch, orchard, disabled):
    env, config = MOD["prepare_trial"](trial)
    profile = trial / "data/eden"
    (profile / "keys").mkdir(parents=True)
    shutil.copyfile(fixture / "fixture.keys", profile / "keys/prod.keys")
    sd = profile / "sdmc"
    sd.mkdir()
    (sd / "studio-ldn-role.txt").write_text(role[0].upper() + "\n")
    registered = profile / "nand/user/Contents/registered"
    registered.mkdir(parents=True)
    if patch:
        for package in (fixture / "update").rglob("*.nca"):
            shutil.copyfile(package, registered / package.name)
    if orchard:
        for package in (fixture / "dlc/Orchard").rglob("*.nca"):
            shutil.copyfile(package, registered / package.name)
    if disabled:
        with config.open("a") as settings:
            settings.write(f"\n[DisabledAddOns]\nsize=1\n1\\title_id={BASE_ID}\n"
                           "1\\title_id\\default=false\n1\\disabled\\size=1\n"
                           "1\\disabled\\1\\d=DLC\n1\\disabled\\1\\d\\default=false\n")
    return env, config


def run_exchange(root, fixture, cli, engine, *, patch, orchard, disabled=False):
    password = secrets.token_hex(10)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as reservation:
        reservation.bind(("127.0.0.1", 0))
        port = reservation.getsockname()[1]
    children = []
    outputs = []

    def launch(command, directory, log, environment, *, control=False):
        output = log.open("wb")
        outputs.append(output)
        process = subprocess.Popen(command, cwd=directory, env=environment,
                                   stdin=subprocess.PIPE if control else subprocess.DEVNULL,
                                   stdout=output, stderr=subprocess.STDOUT)
        children.append(process)
        return process

    try:
        room_profile = root / "room"
        room_profile.mkdir(parents=True)
        environment, _ = MOD["prepare_trial"](room_profile / "profile")
        room_log = root / "room.log"
        room = launch([engine, "--room", "--room-name", "Studio wireless content fixture",
                       "--preferred-game", TITLE, "--bind-address", "127.0.0.1", "--port", str(port),
                       "--max-members", "2", "--password", password], room_profile, room_log, environment, control=True)
        wait_for_message(room, room_log, "Room is open.", 8)

        guests = {}
        for role, nickname in (("host", "TestHost"), ("client", "TestClient")):
            profile = root / role
            env, config = configure(profile, fixture, role, patch=patch, orchard=orchard, disabled=disabled)
            capture = profile / "data/eden/log/eden_log.txt"
            guest = launch([cli, "--config", config, "--game", fixture / f"{TITLE}.xci",
                            "--multiplayer", f"{nickname}:{password}@127.0.0.1:{port}"],
                           profile, root / f"{role}.console.log", env)
            guests[role] = (guest, capture)
            if role == "host":
                wait_for_message(guest, capture, "Created the LDN network.", 18)

        version = "1.0.1" if patch else "1.0.0"
        state = "read" if orchard and not disabled else "off"
        deadline = time.monotonic() + 45
        verified = set()
        while len(verified) < len(guests):
            for role, (process, capture) in guests.items():
                if role in verified:
                    continue
                peer = "client" if role == "host" else "host"
                expected = (f"Switch wireless program {version}", f"Orchard DLC {state}",
                            f"{role.title()} verified {peer} {version} Orchard {state}", "Wireless content PASS")
                observed = logs(capture) if capture.is_file() else ""
                if all(line in observed for line in expected):
                    verified.add(role)
                    print(f"{version}, Orchard {state}: {expected[2]} ({capture})", flush=True)
                elif process.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError(f"Guest did not verify payload: {capture}")
            time.sleep(0.1)
    finally:
        for process in reversed(children):
            if process.poll() is None:
                if process.stdin is not None:
                    process.stdin.close()
                else:
                    process.terminate()
            try:
                process.wait(timeout=3)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=3)
        for output in outputs:
            output.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--eden-cli", type=Path, default=FIXTURE["DLC"]["GUEST"]["EDEN"])
    parser.add_argument("--eden-local", type=Path,
                        default=ROOT / "dist/Engines/Eden Local.app/Contents/MacOS/eden")
    parser.add_argument("--case", choices=("base", "updated", "dlc-disabled"),
                        help="Run one content configuration instead of the whole matrix.")
    args = parser.parse_args()
    fixture = args.fixture.resolve()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    work = Path(tempfile.mkdtemp(prefix="eden-ldn-content-", dir=fixture))
    print(f"Room verification logs: {work}", flush=True)
    for name, patch, orchard, disabled in (("base", False, False, False), ("updated", True, True, False),
                                           ("dlc-disabled", True, True, True)):
        if args.case and name != args.case:
            continue
        for attempt in (1, 2):
            trial = work / (name if attempt == 1 else f"{name}-retry")
            try:
                run_exchange(trial, fixture, args.eden_cli.resolve(), args.eden_local.resolve(),
                             patch=patch, orchard=orchard, disabled=disabled)
                break
            except RuntimeError as error:
                if attempt == 2:
                    raise
                print(f"{error}. Retesting with a fresh room.", flush=True)


if __name__ == "__main__":
    main()

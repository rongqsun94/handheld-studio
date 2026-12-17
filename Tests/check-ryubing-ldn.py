#!/usr/bin/env python3
"""Exercise two original Switch guests over the same Mac's Ryubing relay."""

from pathlib import Path
import argparse
import json
import os
import runpy
import secrets
import shutil
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
HERE = ROOT / ".build/ryubing-ldn-guest"
GUI = ROOT / "dist/Engines/Ryujinx.app/Contents/MacOS/Ryujinx"
RELAY = ROOT / "dist/Handheld Studio.app/Contents/Helpers/ryubing-ldn"
LISTEN = ("127.0.0.1", 30456)
DEVKIT = runpy.run_path(str(ROOT / "Tests/build-switch-motion-fixture.py"))
COMPILE = r'''
for role in host client; do
    host=0
    if [ "$role" = host ]; then host=1; fi
    "$DEVKITPRO/devkitA64/bin/aarch64-none-elf-gcc" \
        -O2 -Wall -Wextra -Werror -fPIE -march=armv8-a+crc+crypto -mtp=soft -D__SWITCH__ \
        -DPROOF_HOST="$host" -DPROOF_LIVE_SECONDS=90 -DPROOF_SHOW_CONSOLE \
        -ffunction-sections -fdata-sections -specs="$DEVKITPRO/libnx/switch.specs" \
        -I"$DEVKITPRO/libnx/include" -L"$DEVKITPRO/libnx/lib" main.c -lnx -o "$role.elf"
    "$DEVKITPRO/tools/bin/nacptool" --create "LDN Guest $role" "Handheld Studio" "1.0.0" "$role.nacp"
    "$DEVKITPRO/tools/bin/elf2nro" "$role.elf" "$role.nro" --nacp="$role.nacp"
done
'''


def build_guests():
    output = HERE / "console-fixtures"
    output.mkdir(parents=True, exist_ok=True)
    mount = DEVKIT["SDK"]
    mount.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="ryubing-ldn.", dir=mount) as directory:
        trial = Path(directory)
        shutil.copyfile(ROOT / "Tests/switch-ldn-guest.c", trial / "main.c")
        devkit = Path(os.environ.get("DEVKITPRO", "/opt/devkitpro")).resolve()
        if (devkit / "devkitA64/bin/aarch64-none-elf-gcc").is_file():
            subprocess.run(["bash", "-euc", COMPILE], cwd=trial, check=True,
                           env={**os.environ, "DEVKITPRO": str(devkit)})
        else:
            DEVKIT["build_in_lima"](trial, [], compile_recipe=COMPILE)
        for role in ("host", "client"):
            shutil.copyfile(trial / f"{role}.nro", output / f"{role}.nro")
    return output


def read(log):
    return log.read_text(errors="replace") if log.exists() else ""


def valid_config(path):
    try:
        return isinstance(json.loads(path.read_text()), dict)
    except (FileNotFoundError, json.JSONDecodeError):
        return False


def wait(label, predicate, timeout, *processes):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        if any(process.poll() is not None for process in processes):
            raise RuntimeError(label + " (process exited)")
        time.sleep(0.05)
    raise RuntimeError(label + " (timeout)")


def staged_profile(work, role, passphrase, defaults, synthetic):
    profile = work / role
    profile.mkdir()
    config = json.loads(defaults.read_text())
    config.update(
        enable_file_log=False,
        enable_discord_integration=False,
        check_updates_on_start=False,
        skip_user_profiles=True,
        show_confirm_exit=False,
        enable_internet_access=False,
        multiplayer_mode=1,
        multiplayer_lan_interface_id="0",
        multiplayer_disable_p2p=True,
        multiplayer_ldn_passphrase=passphrase,
        ldn_server=LISTEN[0],
    )
    (profile / "Config.json").write_text(json.dumps(config, indent=2))
    registered = Path("bis/system/Contents/registered")
    shutil.copytree(synthetic / registered, profile / registered)
    (profile / "system").mkdir()
    shutil.copyfile(synthetic / "system/prod.keys", profile / "system/prod.keys")
    return profile


def port_is_available():
    with socket.socket() as sock:
        try:
            sock.bind(LISTEN)
        except OSError:
            return False
        return True


def main():
    arguments = argparse.ArgumentParser(description="Run two original Switch LDN probes in isolated Ryubing profiles")
    arguments.add_argument("--relay", type=Path, default=RELAY)
    arguments.add_argument("--engine", type=Path, default=GUI)
    arguments.add_argument("--build-only", action="store_true", help="prepare the two original NROs")
    arguments.add_argument("--system-profile", type=Path, help="synthetic version-only profile-gui from check-ryubing-romfs.py")
    arguments.add_argument("--fixtures", type=Path, help="reuse a folder having host.nro and client.nro")
    arguments.add_argument("--wait", type=int, default=55)
    args = arguments.parse_args()
    if not args.build_only and args.system_profile is None:
        arguments.error("--system-profile must identify the original test profile-gui")
    fixtures = args.fixtures or build_guests()
    print(f"Guest fixtures: {fixtures}", flush=True)
    if args.build_only:
        return
    if not port_is_available():
        raise SystemExit("loopback relay port 30456 already busy")
    work = Path(tempfile.mkdtemp(prefix="probe-", dir=HERE))
    print(f"Profile: {work}", flush=True)
    defaults = work / "defaults"
    defaults.mkdir()
    with (work / "defaults.log").open("wb") as capture:
        preparer = subprocess.Popen(
            [args.engine.resolve(), "--no-gui", "--root-data-dir", defaults,
             "--disable-file-logging", "--list-input-ids", (fixtures / "host.nro").resolve()],
            cwd=work, stdout=capture, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
        )
        try:
            wait("default native config was not generated", lambda: valid_config(defaults / "Config.json"),
                 10, preparer)
        finally:
            # The macOS SDL cleanup can wait for a dispatcher that has no event loop in this shortcut.
            if preparer.poll() is None:
                preparer.terminate()
                try:
                    preparer.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    preparer.kill()
                    preparer.wait(timeout=3)
    passphrase = secrets.token_hex(16)
    processes, handles = [], []

    def open_process(command, directory, log, controlled=False):
        env = os.environ.copy()
        env["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
        env["LDN_HOST"] = LISTEN[0]
        env["LDN_PORT"] = str(LISTEN[1])
        output = log.open("wb")
        handles.append(output)
        process = subprocess.Popen(
            [str(part) for part in command], cwd=directory, env=env,
            stdout=output, stderr=subprocess.STDOUT,
            stdin=subprocess.PIPE if controlled else subprocess.DEVNULL,
        )
        processes.append(process)
        return process

    try:
        relay_log = work / "relay.log"
        relay = open_process([args.relay.resolve()], work, relay_log, True)
        wait("relay readiness missing", lambda: "Room is open." in read(relay_log), 12, relay)
        guests = {}
        for role in ("host", "client"):
            rom = fixtures / f"{role}.nro"
            profile = staged_profile(work, role, passphrase, defaults / "Config.json", args.system_profile)
            log = work / f"{role}.log"
            guest = open_process(
                [args.engine.resolve(), "--root-data-dir", profile, "--hide-updates", rom.resolve()],
                work, log,
            )
            print(f"{role} {guest.pid}", flush=True)
            guests[role] = (guest, log)
            if role == "host":
                wait("host did not create LDN room", lambda: "StudioLDN create 0x0" in read(log), args.wait, guest, relay)
        for role, (guest, log) in guests.items():
            need = "StudioLDN peer-bravo-927 0x1" if role == "host" else "StudioLDN host-alpha-416 0x1"
            wait(f"{role} did not receive its exact guest UDP payload", lambda need=need, log=log:
                 need in read(log) and "StudioLDN PASS 0x0" in read(log), args.wait, guest, relay)
            print(f"PASS {role} received {need.split()[1]}", flush=True)
    finally:
        for proc in processes[1:]:
            if proc.poll() is None:
                proc.terminate()
        for proc in reversed(processes):
            if proc.stdin:
                proc.stdin.close()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
        for handle in handles:
            handle.close()


if __name__ == "__main__":
    main()

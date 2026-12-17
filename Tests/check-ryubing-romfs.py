#!/usr/bin/env python3
import argparse
import errno
import hashlib
import json
import os
import pty
import resource
import runpy
import select
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
GUEST = runpy.run_path(str(ROOT / "Tests/check-switch-exefs.py"))
ENGINE = ROOT / "dist/Engines/Ryujinx.app/Contents/MacOS/Ryujinx"
HACPACK = "https://github.com/DarkMatterCore/hacPack.git"
HACPACK_COMMIT = "e506cb58b7843d86df7518156debd28f3b575638"
TITLE_ID = "0100000012ab2000"
MOD_NAME = "Handheld RomFS Demo"
SYSTEM_VERSION_TITLE_ID = "0100000000000809"
FIXTURE_VERSION = "0.0.1"


def build(work, *, source=ROOT / "Tests/switch-romfs-guest.c", title_id=TITLE_ID,
          name="Handheld Mod Probe", services=()):
    configuration = json.loads((ROOT / "Tests/switch-exefs-guest.json").read_text())
    configuration["name"] = name
    configuration["service_access"].extend(services)
    for field in ("program_id", "program_id_range_min", "program_id_range_max"):
        configuration[field] = "0x" + title_id
    config_path = work / "guest.json"
    config_path.write_text(json.dumps(configuration))
    GUEST["build_guest"](work, source=source, configuration=config_path)

    tool_source = work / "hacPack"
    tool_source.mkdir()
    with (work / "hacpack-build.log").open("wb") as log:
        for command in (["git", "init", "-q"],
                        ["git", "fetch", "-q", "--depth=1", HACPACK, HACPACK_COMMIT],
                        ["git", "checkout", "-q", "--detach", HACPACK_COMMIT]):
            subprocess.run(command, cwd=tool_source, check=True, stdout=log, stderr=log)
        shutil.copyfile(tool_source / "config.mk.template", tool_source / "config.mk")
        subprocess.run(["make", "-j4"], cwd=tool_source, check=True, stdout=log, stderr=log)

    original = work / "original"
    original.mkdir()
    (original / "fixture.txt").write_text("Original RomFS message\n")
    overlay = work / "overlay" / MOD_NAME
    (overlay / "romfs").mkdir(parents=True)
    (overlay / "romfs/fixture.txt").write_text("Studio LayeredFS replacement\n")

    # These deterministic values are used only for the archives in this test.
    header = hashlib.sha256(b"Handheld Studio synthetic RomFS fixture header").hexdigest()
    area = hashlib.sha256(b"Handheld Studio synthetic RomFS fixture area").hexdigest()[:32]
    keys = f"header_key = {header}\nkey_area_key_application_00 = {area}\n"
    key_file = work / "fixture.keys"
    key_file.write_text(keys)
    for profile in (work / "profile-off", work / "profile-on"):
        (profile / "system").mkdir(parents=True)
        (profile / "system/prod.keys").write_text(keys)
    shutil.copytree(overlay, work / "profile-on/mods/contents" / title_id / MOD_NAME)
    with (work / "hacpack-build.log").open("ab") as log:
        subprocess.run([tool_source / "hacpack", "-k", key_file, "--type", "nca", "--ncatype", "program",
                        "--titleid", title_id, "--plaintext", "--noselfsignncasig2", "--exefsdir", "exefs",
                        "--romfsdir", "original", "-o", "nca"], cwd=work, check=True, stdout=log, stderr=log)
    archive, = (work / "nca").glob("*.nca")
    return archive


def build_gui_profile(work):
    version_source = work / "synthetic-system-version"
    romfs = version_source / "romfs"
    romfs.mkdir(parents=True)
    # Ryubing's HLE reads this fixed-width record as the system version. The file
    # contains only fixture bytes and is used in the isolated test profile.
    version_record = (
        bytes((0, 0, 1, 0, 0, 1, 0, 0))
        + b"STUDIO TEST".ljust(0x20, b"\0")
        + hashlib.sha256(b"Handheld Studio synthetic version record").hexdigest().encode()
        + FIXTURE_VERSION.encode().ljust(0x18, b"\0")
        + b"Handheld Studio synthetic test record".ljust(0x80, b"\0")
    )
    (romfs / "file").write_bytes(version_record)
    key_file = work / "fixture.keys"
    with (work / "hacpack-build.log").open("ab") as log:
        subprocess.run([work / "hacPack/hacpack", "-k", key_file, "--type", "nca", "--ncatype", "data",
                        "--titleid", SYSTEM_VERSION_TITLE_ID, "--plaintext", "--romfsdir", "romfs", "-o", "nca"],
                       cwd=version_source, check=True, stdout=log, stderr=log)
    archive, = (version_source / "nca").glob("*.nca")
    profile = work / "profile-gui"
    (profile / "system").mkdir(parents=True)
    shutil.copyfile(key_file, profile / "system/prod.keys")
    registered = profile / "bis/system/Contents/registered" / archive.name
    registered.mkdir(parents=True)
    shutil.copyfile(archive, registered / "00")
    return profile


def verify(engine, profile, archive, *, enabled, expected_version=None):
    command = [engine, "--no-gui", "--enable-debug-logs", "--profile", "RyuPlayer",
               "--root-data-dir", profile, archive]
    environment = {**os.environ, "SDL_VIDEODRIVER": "offscreen", "SDL_AUDIODRIVER": "dummy"}
    read_end, write_end = pty.openpty()
    output = bytearray()
    capture = profile / "ryubing.log"
    ready = f"[{TITLE_ID}] [64-bit]".encode()
    try:
        with subprocess.Popen(command, cwd=profile, env=environment, stdin=subprocess.DEVNULL,
                              stdout=write_end, stderr=write_end) as process:
            os.close(write_end)
            write_end = None
            deadline = time.monotonic() + 10
            try:
                with capture.open("wb") as log:
                    while time.monotonic() < deadline:
                        if not select.select([read_end], [], [], 0.25)[0]:
                            continue
                        try:
                            chunk = os.read(read_end, 65536)
                        except OSError as error:
                            if error.errno != errno.EIO:
                                raise
                            break
                        if not chunk:
                            break
                        log.write(chunk)
                        output.extend(chunk)
                        if b"Loader Start: Application Loaded:" in output and ready in output:
                            break
            finally:
                if process.poll() is None:
                    process.kill()
    finally:
        os.close(read_end)
        if write_end is not None:
            os.close(write_end)

    started = b"Loading as NCA." in output and b"Loader Start: Application Loaded:" in output and ready in output
    found = f"Found enabled mod '{MOD_NAME}' [R]".encode() in output
    merged = b"Replaced 1 file(s) over 1 mod(s)." in output and b"Using modded RomFS" in output
    if not started or found != enabled or merged != enabled:
        raise SystemExit(f"Unexpected RomFS loader result in {capture}")
    if expected_version is not None:
        expected_line = f"Using Firmware Version: {expected_version}".encode()
        if not any(line.endswith(expected_line) for line in output.splitlines()):
            raise SystemExit(f"Ryubing did not recognize synthetic version {expected_version}. See {capture}")
        print(f"Ryubing recognized synthetic version {expected_version}: {capture}")
    print(f"Ryubing loaded the original NCA with mod {'enabled' if enabled else 'absent'}: {capture}")


def main():
    parser = argparse.ArgumentParser(description="Build an original Switch archive and check Ryubing's RomFS loader.")
    parser.add_argument("--ryubing", type=Path, default=ENGINE)
    parser.add_argument("--build-only", action="store_true", help="Prepare test files without running Ryubing.")
    parser.add_argument("--gui-profile", action="store_true",
                        help="Also prepare a profile with the synthetic version record for desktop testing.")
    options = parser.parse_args()
    engine = options.ryubing.resolve()
    if not options.build_only and not os.access(engine, os.X_OK):
        parser.error(f"Missing Ryubing executable {engine}")

    scratch = GUEST["WORK"]
    scratch.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="ryubing-romfs.", dir=scratch))
    print(f"Verification files: {work}", flush=True)
    archive = build(work)
    print(f"Original NCA: {archive}")
    print(f"Original RomFS mod folder: {work / 'overlay' / MOD_NAME}")
    gui_profile = build_gui_profile(work) if options.gui_profile else None
    if gui_profile is not None:
        print(f"Isolated GUI profile: {gui_profile}")
    if not options.build_only:
        # There may be no Vulkan-capable offscreen driver. This check ends at the native loader.
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        verify(engine, work / "profile-off", archive, enabled=False)
        verify(engine, work / "profile-on", archive, enabled=True)
        if gui_profile is not None:
            verify(engine, gui_profile, archive, enabled=False, expected_version=FIXTURE_VERSION)


if __name__ == "__main__":
    main()

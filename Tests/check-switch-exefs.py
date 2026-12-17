#!/usr/bin/env python3
import argparse
import errno
import os
import pty
import select
import shutil
import subprocess
import tempfile
import time
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".build/switch-local-sdk"
IMAGE = "docker.io/devkitpro/devkita64@sha256:645416b7ca52cbeccec64423d8a536e7f856521eceb964d4e7feeff54c5001f4"
EDEN = ROOT / ".build/eden-macos-network/qt/bin/eden-cli"
PACKAGE_NAME = "Handheld ExeFS Probe.nsp"
COMPILE = r"""
export DEVKITPRO=/opt/devkitpro
mkdir -p exefs
"$DEVKITPRO/devkitA64/bin/aarch64-none-elf-gcc" \
    -O2 -Wall -fPIE -march=armv8-a+crc+crypto -mtp=soft -D__SWITCH__ \
    -ffunction-sections -fdata-sections -specs="$DEVKITPRO/libnx/switch.specs" \
    -I"$DEVKITPRO/libnx/include" -L"$DEVKITPRO/libnx/lib" \
    switch-exefs-guest.c -lnx -o guest.elf
"$DEVKITPRO/tools/bin/elf2nso" guest.elf exefs/main
"$DEVKITPRO/tools/bin/npdmtool" switch-exefs-guest.json exefs/main.npdm
"$DEVKITPRO/tools/bin/build_pfs0" exefs "$1"
"""
RECEIPTS = (
    b"as NSP...",
    b"loaded module main @",
    b"0100000012AB1000",
    b"HandheldNSP original Switch guest executed",
    b"HandheldNSP guest updated its console",
)


def build_guest(trial, *, source=ROOT / "Tests/switch-exefs-guest.c",
                configuration=ROOT / "Tests/switch-exefs-guest.json"):
    lima_home = ROOT / ".build/ls"
    environment = {**os.environ, "LIMA_HOME": str(lima_home)}
    start = ["limactl", "start", "--tty=false"]
    if (lima_home / "s/lima.yaml").is_file():
        start.append("s")
    else:
        start += ["--name=s", "--vm-type=vz", "--mount-type=virtiofs",
                  f"--mount-only={WORK}:w", "--cpus=4", "--memory=4", "--disk=10",
                  "--containerd=system", "template:debian-12"]
    subprocess.run(start, env=environment, check=True)

    shutil.copyfile(source, trial / "switch-exefs-guest.c")
    shutil.copyfile(configuration, trial / "switch-exefs-guest.json")

    vm = ["limactl", "shell", "s"]
    nerdctl = vm + ["sudo", "nerdctl"]
    uid = subprocess.check_output(vm + ["id", "-u"], env=environment, text=True).strip()
    gid = subprocess.check_output(vm + ["id", "-g"], env=environment, text=True).strip()
    subprocess.run(nerdctl + [
        "run", "--rm", "--pull=missing", "--network=none", "--user", f"{uid}:{gid}",
        "--volume", f"{WORK}:/work", "--workdir", f"/work/{trial.name}",
        IMAGE, "bash", "-euc", COMPILE, "build-exefs", PACKAGE_NAME,
    ], env=environment, check=True)


def verify_guest(engine, trial):
    profile = trial / "eden"
    environment = {**os.environ, "SDL_VIDEODRIVER": "dummy", "SDL_AUDIODRIVER": "dummy"}
    for directory in ("data", "config", "cache"):
        directory_path = profile / directory
        directory_path.mkdir(parents=True)
        environment[f"XDG_{directory.upper()}_HOME"] = str(directory_path)

    config = profile / "cli.ini"
    config.write_text(
        "[Renderer]\nbackend\\default=false\nbackend=2\n"
        "[Miscellaneous]\nlog_filter\\default=false\n"
        "log_filter=*:Info Debug.Emulated:Info Loader:Debug\n"
    )
    capture = trial / "eden-exefs.log"
    args = [engine, "--config", config, "--game", trial / PACKAGE_NAME]
    read_end, write_end = pty.openpty()
    try:
        with subprocess.Popen(args, cwd=profile, env=environment, stdin=subprocess.DEVNULL,
                              stdout=write_end, stderr=write_end) as process:
            os.close(write_end)
            write_end = None
            captured = bytearray()
            deadline = time.monotonic() + 20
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
                        captured.extend(chunk)
                        if all(receipt in captured for receipt in RECEIPTS):
                            print(f"Eden loaded the NSP and received both guest messages. Log: {capture}")
                            return
            finally:
                # The interactive guest waits for Plus, so stop only this test process.
                if process.poll() is None:
                    process.kill()
    finally:
        os.close(read_end)
        if write_end is not None:
            os.close(write_end)
    missing = [receipt.decode() for receipt in RECEIPTS if receipt not in captured]
    raise SystemExit(f"Missing Eden receipts: {', '.join(missing)}. See {capture}")


def main():
    parser = argparse.ArgumentParser(description="Build and verify the original Switch ExeFS guest.")
    parser.add_argument("--eden-cli", default=EDEN, type=Path, help="Select a native Eden CLI build.")
    parser.add_argument("--build-only", action="store_true", help="Build the NSP for the desktop app.")
    options = parser.parse_args()
    engine = options.eden_cli.resolve()
    if not options.build_only and not os.access(engine, os.X_OK):
        parser.error(f"Missing executable {engine}. See Tests/eden-native-build.md.")

    WORK.mkdir(parents=True, exist_ok=True)
    trial = Path(tempfile.mkdtemp(prefix="exefs-proof.", dir=WORK))
    build_guest(trial)
    print(f"Original NSP: {trial / PACKAGE_NAME}")
    if not options.build_only:
        verify_guest(engine, trial)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SDK = ROOT / ".build/switch-local-sdk"
IMAGE = "docker.io/devkitpro/devkita64@sha256:645416b7ca52cbeccec64423d8a536e7f856521eceb964d4e7feeff54c5001f4"
FIXTURE = ROOT / ".build/switch-motion-fixture/motion.nro"
SOURCE = ROOT / "Tests/switch-motion-guest.c"
COMPILE = r"""
"$DEVKITPRO/devkitA64/bin/aarch64-none-elf-gcc" \
    -O2 -Wall -Wextra -Werror -fPIE -march=armv8-a+crc+crypto -mtp=soft -D__SWITCH__ \
    -ffunction-sections -fdata-sections -specs="$DEVKITPRO/libnx/switch.specs" \
    -I"$DEVKITPRO/libnx/include" -L"$DEVKITPRO/libnx/lib" \
    "$@" \
    switch-motion-guest.c -lnx -lm -o motion.elf
"$DEVKITPRO/tools/bin/nacptool" --create "Switch Motion Diagnostic" "Handheld Studio" "1.0.0" motion.nacp
"$DEVKITPRO/tools/bin/elf2nro" motion.elf motion.nro --nacp=motion.nacp
"""


def build_fixture(controller_applet=False):
    SDK.mkdir(parents=True, exist_ok=True)
    target = FIXTURE.with_name("motion-applet.nro") if controller_applet else FIXTURE
    flags = ["-DHHS_MOTION_CONTROLLER_APPLET"] if controller_applet else []
    with tempfile.TemporaryDirectory(prefix="motion.", dir=SDK) as path:
        trial = Path(path)
        shutil.copyfile(SOURCE, trial / SOURCE.name)
        local_devkit = Path(os.environ.get("DEVKITPRO", "/opt/devkitpro"))
        if (local_devkit / "devkitA64/bin/aarch64-none-elf-gcc").is_file():
            environment = {**os.environ, "DEVKITPRO": str(local_devkit.resolve())}
            subprocess.run(["bash", "-euc", COMPILE, "motion-fixture", *flags], cwd=trial, env=environment, check=True)
        else:
            build_in_lima(trial, flags)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(trial / FIXTURE.name, target)
    return target


def build_in_lima(trial, flags, *, compile_recipe=COMPILE):
    lima = ROOT / ".build/ls"
    if not (lima / "s/lima.yaml").is_file():
        raise SystemExit("Install devkitA64 and libnx, or prepare the Lima SDK with Tests/check-switch-exefs.py --build-only.")
    environment = {**os.environ, "LIMA_HOME": str(lima)}
    subprocess.run(["limactl", "start", "--tty=false", "s"], env=environment, check=True)
    vm = ["limactl", "shell", "s"]
    uid = subprocess.check_output(vm + ["id", "-u"], env=environment, text=True).strip()
    gid = subprocess.check_output(vm + ["id", "-g"], env=environment, text=True).strip()
    subprocess.run(vm + [
        "sudo", "nerdctl", "run", "--rm", "--pull=missing", "--network=none", "--user", f"{uid}:{gid}",
        "--volume", f"{SDK}:/work", "--workdir", f"/work/{trial.name}",
        IMAGE, "bash", "-euc", "export DEVKITPRO=/opt/devkitpro\n" + compile_recipe, "switch-fixture", *flags,
    ], env=environment, check=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Build an original Switch motion diagnostic.")
    parser.add_argument("--controller-applet", action="store_true", help="request controller selection during guest boot")
    print(build_fixture(parser.parse_args().controller_applet))

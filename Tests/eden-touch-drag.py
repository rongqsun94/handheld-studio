#!/usr/bin/env python3
import argparse
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DRIVER = Path("src/input_common/drivers/touch_screen.cpp")
PATCH = ROOT / "Scripts/patches/eden-touch-drag-v0.2.1.patch"


def cache_value(cache, name):
    return next(line.split("=", 1)[1] for line in cache if line.startswith(f"{name}:"))


def apply_patch(directory, *options):
    return subprocess.run(
        ["git", "apply", *options, PATCH], cwd=directory, capture_output=True, text=True
    )


def main():
    parser = argparse.ArgumentParser(description="Compare the stock and repaired Eden touch drivers")
    parser.add_argument(
        "build", type=Path, nargs="?", default=ROOT / ".build/eden-macos-network/qt",
        help="configured and built macOS Eden CMake Unix Makefiles directory",
    )
    build = parser.parse_args().build.resolve()
    cache = (build / "CMakeCache.txt").read_text().splitlines()
    source = Path(cache_value(cache, "CMAKE_HOME_DIRECTORY"))
    compiler = cache_value(cache, "CMAKE_CXX_COMPILER")
    flags_file = build / "src/input_common/CMakeFiles/input_common.dir/flags.make"
    flag_keys = ("CXX_DEFINES = ", "CXX_INCLUDES = ", "CXX_FLAGS = ")
    flags = [
        arg for line in flags_file.read_text().splitlines() if line.startswith(flag_keys)
        for arg in shlex.split(line.split(" = ", 1)[1])
    ]
    libraries = [
        build / "src/input_common/libinput_common.a",
        build / "src/common/libcommon.a",
        build / "_deps/fmt-build/libfmt.a",
    ]

    with tempfile.TemporaryDirectory(prefix="eden-touch-drag-") as folder:
        stock = Path(folder) / "stock"
        fixed = Path(folder) / "fixed"
        (stock / DRIVER).parent.mkdir(parents=True)
        shutil.copyfile(source / DRIVER, stock / DRIVER)
        # Use the same harness even if the configured source already has the backport.
        if apply_patch(stock, "--reverse", "--check").returncode == 0:
            reversed_patch = apply_patch(stock, "--reverse")
            if reversed_patch.returncode:
                raise SystemExit(reversed_patch.stderr)
        shutil.copytree(stock, fixed)
        applied = apply_patch(fixed)
        if applied.returncode:
            raise SystemExit(applied.stderr)

        outcomes = []
        for implementation in (stock, fixed):
            executable = implementation / "verify-touch"
            compiled = subprocess.run([
                compiler, *flags, ROOT / "Tests/eden-touch-drag.cpp", implementation / DRIVER,
                *libraries, "-framework", "CoreFoundation", "-o", executable,
            ])
            if compiled.returncode:
                raise SystemExit(f"Could not link the {implementation.name} touch test")
            outcome = subprocess.run([executable], capture_output=True, text=True)
            print(f"{implementation.name} driver exit {outcome.returncode}")
            print(outcome.stdout, end="")
            outcomes.append(outcome)

    old, repaired = outcomes
    if old.returncode != 1 or "FAIL finger 0 stays active after a drag update" not in old.stdout:
        raise SystemExit("The stock driver did not reproduce the expected touch release")
    if repaired.returncode != 0 or repaired.stdout.count("PASS ") != 8:
        raise SystemExit("The repaired driver did not pass all touch checks")


if __name__ == "__main__":
    main()

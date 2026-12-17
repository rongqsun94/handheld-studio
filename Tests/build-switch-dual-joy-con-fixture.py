#!/usr/bin/env python3
"""Build the original two-player Switch input diagnostic with devkitA64 and libnx."""

import argparse
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SDK = ROOT / '.build/switch-local-sdk'
OUTPUT = ROOT / '.build/switch-dual-joy-con-fixture'
SOURCE = Path(__file__).with_name('switch-dual-joy-con-guest.c')
COMPILE = r'''
"$DEVKITPRO/devkitA64/bin/aarch64-none-elf-gcc" \
    -O2 -Wall -Wextra -Werror -fPIE -march=armv8-a+crc+crypto -mtp=soft -D__SWITCH__ \
    -ffunction-sections -fdata-sections -specs="$DEVKITPRO/libnx/switch.specs" \
    -I"$DEVKITPRO/libnx/include" -L"$DEVKITPRO/libnx/lib" \
    "$@" switch-dual-joy-con-guest.c -lnx -lm -o diagnostic.elf
"$DEVKITPRO/tools/bin/nacptool" --create "Switch Dual Joy-Con Diagnostic" "Handheld Studio" "1.0.0" diagnostic.nacp
"$DEVKITPRO/tools/bin/elf2nro" diagnostic.elf diagnostic.nro --nacp=diagnostic.nacp
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--controller-applet', action='store_true', help='ask the guest to open the two-player controller selector')
    applet = parser.parse_args().controller_applet
    flags = ['-DHHS_DUAL_JOY_CON_APPLET'] if applet else []
    SDK.mkdir(parents=True, exist_ok=True)
    OUTPUT.mkdir(parents=True, exist_ok=True)
    target = OUTPUT / ('dual-joy-con-applet.nro' if applet else 'dual-joy-con.nro')
    with tempfile.TemporaryDirectory(prefix='dual-joy-con.', dir=SDK) as temporary:
        work = Path(temporary)
        shutil.copy2(SOURCE, work / SOURCE.name)
        local_devkit = Path(os.environ.get('DEVKITPRO', '/opt/devkitpro'))
        if (local_devkit / 'devkitA64/bin/aarch64-none-elf-gcc').is_file():
            subprocess.run(['bash', '-euc', COMPILE, 'dual-joy-con-fixture', *flags], cwd=work,
                           env={**os.environ, 'DEVKITPRO': str(local_devkit.resolve())}, check=True)
        else:
            shared_builder = runpy.run_path(str(Path(__file__).with_name('build-switch-motion-fixture.py')))
            shared_builder['build_in_lima'](work, flags, compile_recipe=COMPILE)
        shutil.copyfile(work / 'diagnostic.nro', target)
    print(target)


if __name__ == '__main__':
    main()

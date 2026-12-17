#!/usr/bin/env python3
"""Build two original GBA Wireless Adapter diagnostic cartridges."""

import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Tests"
LINK_SDK = ROOT / ".build" / "rfu-guest-sdk"
LINK_REVISION = "e4095caec70e778c351542a48bc35c7d2d2f3a50"
LINK_UPSTREAM = "https://github.com/afska/gba-link-connection.git"
LOCAL_ARM_TOOLS = (
    ROOT / ".build/3ds-local-sdk/arm-gnu-toolchain-14.2.rel1-darwin-arm64-arm-none-eabi/bin"
)
LINKER_SCRIPT = """
ENTRY(romEntry)
MEMORY
{
    rom (rx)    : ORIGIN = 0x08000000, LENGTH = 32M
    iwram (rwx) : ORIGIN = 0x03000000, LENGTH = 32K
    ewram (rw)  : ORIGIN = 0x02000000, LENGTH = 256K
}
SECTIONS
{
    .rom_header : { KEEP(*(.rom_header)) } >rom
    .text : { *(.text.start) *(.text*) *(.rodata*) . = ALIGN(4); } >rom
    .iwram :
    {
        _iwram_start = .;
        *(.iwram*)
        . = ALIGN(4);
        _iwram_end = .;
    } >iwram AT>rom
    _iwram_load = LOADADDR(.iwram);
    .data :
    {
        _data_start = .;
        *(.data*)
        . = ALIGN(4);
        _data_end = .;
    } >ewram AT>rom
    _data_load = LOADADDR(.data);
    .bss (NOLOAD) :
    {
        _bss_start = .;
        *(.bss*) *(COMMON)
        . = ALIGN(4);
        _bss_end = .;
    } >ewram
    /DISCARD/ : { *(.ARM.exidx*) *(.ARM.extab*) *(.note*) *(.comment*) }
}
"""


def find_toolchain(explicit):
    if explicit:
        folder = explicit.resolve()
    elif (LOCAL_ARM_TOOLS / "arm-none-eabi-g++").is_file():
        folder = LOCAL_ARM_TOOLS
    elif compiler := shutil.which("arm-none-eabi-g++"):
        folder = Path(compiler).parent
    else:
        raise SystemExit("Pass --toolchain with the bin directory of an Arm GNU bare-metal toolchain.")
    return (folder / "arm-none-eabi-g++", folder / "arm-none-eabi-objcopy")


def prepare_link_sdk():
    if not (LINK_SDK / ".git").is_dir():
        LINK_SDK.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(
            ["git", "clone", "--filter=blob:none", "--no-checkout", LINK_UPSTREAM, LINK_SDK],
            check=True,
        )
        subprocess.run(["git", "-C", LINK_SDK, "checkout", "--detach", LINK_REVISION], check=True)
    revision = subprocess.check_output(["git", "-C", LINK_SDK, "rev-parse", "HEAD"], text=True).strip()
    if revision != LINK_REVISION:
        raise SystemExit(f"Unexpected Wireless Adapter SDK revision: {revision}")
    return LINK_SDK / "lib"


def make_guest(work, output, include, tools, host):
    compiler, objcopy = tools
    side = "Host" if host else "Client"
    elf = work / f"rfu-{side.lower()}.elf"
    subprocess.run(
        [compiler, "-std=gnu++17", "-mcpu=arm7tdmi", "-marm", "-Os",
         "-ffreestanding", "-fno-exceptions", "-fno-rtti", "-fno-threadsafe-statics",
         "-fno-unwind-tables", "-fno-asynchronous-unwind-tables", "-fno-tree-loop-distribute-patterns",
         "-I", include, f"-DRFU_HOST={int(host)}",
         SOURCE / "gba-rfu-start.s", SOURCE / "gba-rfu-guest.cpp",
         "-nostartfiles", "-nostdlib", "-Wl,--build-id=none", "-T", work / "gba.ld",
         "-o", elf, "-lgcc"],
        check=True,
    )
    rom = output / f"RFU-{side}.gba"
    subprocess.run([objcopy, "-O", "binary", elf, rom], check=True)
    data = bytearray(rom.read_bytes())
    title = f"RFU {side.upper()}".encode()
    data[0xA0:0xAC] = title.ljust(12, b"\0")
    data[0xAC:0xB2] = b"RFH100" if host else b"RFC100"
    data[0xB2] = 0x96
    data[0xBD] = (-0x19 - sum(data[0xA0:0xBD])) & 0xFF
    assert b"SRAM_V113" in data
    rom.write_bytes(data)
    return rom


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT / ".build/gba-rfu-guests")
    parser.add_argument("--toolchain", type=Path, help="bin directory containing arm-none-eabi-g++ and objcopy")
    args = parser.parse_args()
    tools = find_toolchain(args.toolchain)
    include = prepare_link_sdk()
    args.output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="handheld-gba-rfu-") as temporary:
        work = Path(temporary)
        (work / "gba.ld").write_text(LINKER_SCRIPT)
        for host in (True, False):
            print(make_guest(work, args.output, include, tools, host))


if __name__ == "__main__":
    main()

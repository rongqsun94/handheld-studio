#!/usr/bin/env python3
"""Build an original DS/DSi cartridge and controlled 512 KiB Flash save images.

The ARM9 cartridge starts with the original SPI probe in ds-cartridge-behavior.py.
It adds a screen indicator for its DS/DSi mode and the byte it read. No retail
ROM, system image or material from the game identified by the header is used.
"""

import argparse
from pathlib import Path
import runpy
import struct
import tempfile


CHECKS = runpy.run_path(str(Path(__file__).with_name('ds-cartridge-behavior.py')))
SEED_BYTE = 0x7E
COLORS = {
    'TwlGreen': (40, 216, 40),
    'NtrYellow': (224, 208, 40),
    'RestoredBlue': (40, 56, 224),
    'FailureRed': (224, 40, 40),
}

VIDEO = """
static inline __attribute__((always_inline)) unsigned is_twl(void) {
    return *(volatile unsigned*)0x04004008 & 0x80000000;
}

static inline __attribute__((always_inline)) void show_result(unsigned flash) {
    uint16_t color = FailureRed;
    if (flash == MarkerByte) color = is_twl() ? TwlGreen : NtrYellow;
    if (flash == SeedValue && !is_twl()) color = RestoredBlue;
    *(volatile uint8_t*)0x04000240 = 0x80;  // VRAM A, LCDC display memory
    *(volatile uint32_t*)0x04000000 = 2u << 16;
    volatile uint16_t* screen = (volatile uint16_t*)0x06800000;
    for (unsigned i = 0; i < 256u * 192u; i++) screen[i] = color;
}
"""


def rgb555(rgb):
    return sum((value >> 3) << (index * 5) for index, value in enumerate(rgb))


def build_diagnostic(destination, work):
    source = work / 'dsi-save-guest.c'
    code = CHECKS['GUEST']
    for original, replacement in (
        ('__attribute__((noreturn)) void probe', VIDEO + '\n__attribute__((noreturn)) void probe'),
        ('result[1] == 0xFF', 'is_twl() && result[1] == SeedValue'),
        ('result[3] = Completed;', 'result[3] = Completed;\n    show_result(result[2]);'),
    ):
        if code.count(original) != 1:
            raise ValueError(f'Expected exactly one insertion point in the original cartridge diagnostic: {original}')
        code = code.replace(original, replacement)
    source.write_text(code, encoding='utf-8')
    program = CHECKS['compile_arm9_guest'](
        source, HasInfrared=1, Program=1, Address=CHECKS['FLASH_ADDRESS'], ResultAddress=CHECKS['RESULT'],
        MarkerByte=CHECKS['VALUE'], Completed=CHECKS['MARKER'], SeedValue=SEED_BYTE,
        **{name: rgb555(color) for name, color in COLORS.items()},
    )
    if len(program) > 0x1000 or len(program) % 4 != 0:
        raise ValueError('The compiled ARM9 diagnostic does not fit its aligned DSi section.')

    staged = work / 'cartridge.nds'
    CHECKS['nds_diagnostic'](staged, 'IRBJ', program, title=b'DSI SAVE')
    rom = bytearray(staged.read_bytes())
    rom[0x1C] = 1  # Include the ARM9i and ARM7i sections without encryption.
    struct.pack_into('<I', rom, 0x1B0, 0x3F)  # Allow the original diagnostic in all DSi regions.
    struct.pack_into('<8I', rom, 0x1C0, 0x10000, 0, 0x02004800, len(program),
                     0x11000, 0, 0x02380000, 4)
    rom[0x10000:0x10000 + len(program)] = program
    struct.pack_into('<I', rom, 0x11000, 0xEAFFFFFE)  # Original idle loop for ARM7i.
    struct.pack_into('<H', rom, 0x15E, CHECKS['crc16'](rom[:0x15E]))
    (destination / 'DSi Save Diagnostic.nds').write_bytes(rom)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path)
    destination = parser.parse_args().destination
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='handheld-dsi-save-fixture-') as temporary:
        build_diagnostic(destination, Path(temporary))

    image = bytearray([0xFF]) * CHECKS['FLASH_SIZE']
    image[CHECKS['FLASH_ADDRESS']] = SEED_BYTE
    (destination / 'Seed.sav').write_bytes(image)
    image[CHECKS['FLASH_ADDRESS']] = CHECKS['VALUE']
    (destination / 'Progress.sav').write_bytes(image)


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""Create small patches for verified public homebrew test cartridges."""

import argparse
import binascii
from pathlib import Path
import platform
import struct
import subprocess


PROJECT = Path(__file__).resolve().parents[1]
FIXTURES = PROJECT / '.build/fixtures'


def replaced(source, old, new):
    assert len(old) == len(new) and source.count(old) == 1, old
    offset = source.index(old)
    return offset, source[:offset] + new + source[offset + len(old):]


def variable_length(number):
    output = bytearray()
    while number >= 128:
        output.append(number & 127)
        number = (number >> 7) - 1
    output.append(number | 128)
    return bytes(output)


def checksums(body, source, target):
    body += struct.pack('<II', binascii.crc32(source), binascii.crc32(target))
    return body + struct.pack('<I', binascii.crc32(body))


def write_bps(path, source, target):
    changes = [index for index, (old, new) in enumerate(zip(source, target)) if old != new]
    assert len(source) == len(target) and changes
    start, end = changes[0], changes[-1] + 1
    body = (b'BPS1' + variable_length(len(source)) + variable_length(len(target)) + variable_length(0)
            + variable_length((start - 1) << 2)
            + variable_length(((end - start - 1) << 2) | 1) + target[start:end]
            + variable_length((len(target) - end - 1) << 2))
    path.write_bytes(checksums(body, source, target))


def write_ups(path, source, target):
    assert len(source) == len(target)
    body = bytearray(b'UPS1' + variable_length(len(source)) + variable_length(len(target)))
    relative = 0
    index = 0
    while index < len(source):
        if source[index] == target[index]:
            index += 1
            continue
        body.extend(variable_length(index - relative))
        while index < len(source) and source[index] != target[index]:
            body.append(source[index] ^ target[index])
            index += 1
        body.append(0)
        index += 1
        relative = index
    path.write_bytes(checksums(bytes(body), source, target))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=PROJECT / '.build/cartridge-patches-fixtures')
    parser.add_argument('--xdelta', type=Path, default=PROJECT / '.build/xdelta3' / platform.machine() / 'xdelta3')
    parser.add_argument('--without-xdelta', action='store_true', help='generate only IPS, UPS, and BPS inputs')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)

    dmg = (FIXTURES / 'dmg-acid2.gb').read_bytes()
    offset, inverted = replaced(dmg, b'\x3e\xe4\xe0\x47', b'\x3e\x1b\xe0\x47')
    (args.output / 'Palette invert.ips').write_bytes(b'PATCH' + (offset + 1).to_bytes(3, 'big')
                                                     + b'\x00\x01\x1bEOF')
    (args.output / 'Expected inverted.gb').write_bytes(inverted)

    conway = (FIXTURES / 'conways-conquerors.gbc').read_bytes()
    _, new_menu = replaced(conway, b'MAIN MENU', b'PATCH RUN')
    write_bps(args.output / 'Menu text.bps', conway, new_menu)
    (args.output / 'Expected new menu.gbc').write_bytes(new_menu)

    gba = (FIXTURES / 'varooom-3d.gba').read_bytes()
    _, gba_menu = replaced(gba, b'RACE\0\0\0\0OPTIONS', b'PLAY\0\0\0\0OPTIONS')
    write_ups(args.output / 'Race menu.ups', gba, gba_menu)
    (args.output / 'Expected race menu.gba').write_bytes(gba_menu)

    if not args.without_xdelta:
        ds = FIXTURES / 'quina.nds'
        _, translated = replaced(ds.read_bytes(), b'Aperte START', b'Press START!')
        target = args.output / 'Expected start prompt.nds'
        target.write_bytes(translated)
        subprocess.run([args.xdelta, '-e', '-f', '-s', ds, target, args.output / 'English prompt.xdelta'], check=True)


if __name__ == '__main__':
    main()

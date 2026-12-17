#!/usr/bin/env python3
"""Generate reference NSZ/XCZ fixtures with nicoboss/nsz 5.0.0.

Run from the project directory. The first command prints a Verification files
directory. Supply that absolute path to the final command.

python3 Tests/check-switch-xci.py --build-only
python3 -m venv .build/switch-nsz-qa/python
.build/switch-nsz-qa/python/bin/python -m pip install zstandard==0.25.0 pycryptodome==3.23.0 enlighten==1.14.1 blessed==1.21.0 prefixed==0.9.0 wcwidth==0.2.13
git clone --depth 1 --branch 5.0.0 https://github.com/nicoboss/nsz.git .build/switch-nsz-qa/nsz-5.0.0
.build/switch-nsz-qa/python/bin/python Tests/check-switch-compressed.py /absolute/path/to/verification-files

Inputs use the original Handheld ROMFS guest and its deterministic synthetic
keys. The helper verifies every standalone decoded member against that source
since the upstream package writer can record incorrect outer offsets or sizes.
"""
import argparse
import hashlib
from pathlib import Path
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / '.build/switch-nsz-qa'
UPSTREAM = WORK / 'nsz-5.0.0'
REVISION = '78a12fe652a1f5ea4a7d8d1ca1d3dab80df1b377'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def fixture_only_keys(fixture, keys):
    from Crypto.Cipher import AES

    header = hashlib.sha256(b'Handheld Studio synthetic RomFS fixture header').hexdigest()
    area = hashlib.sha256(b'Handheld Studio synthetic RomFS fixture area').digest()[:16]
    expected = f'header_key = {header}\nkey_area_key_application_00 = {area.hex()}\n'
    if (fixture / 'fixture.keys').read_text() != expected:
        raise SystemExit('Expected only the two deterministic keys from check-switch-xci.py.')
    keys.keys.clear()
    keys.keys['header_key'] = header
    keys.loadedKeysFile = 'deterministic original fixture'

    def unwrap(value, key_generation):
        assert key_generation == 0, key_generation
        return AES.new(area, AES.MODE_ECB).decrypt(value)

    # The package builder uses a directly supplied synthetic area key. Feed it to
    # the upstream unwrap boundary, without changing any parser, codec or writer.
    keys.unwrapAesWrappedTitlekey = unwrap


def upstream_compatible_xci(source, destination):
    original = source.read_bytes()
    original_root, root_size = struct.unpack_from('<QQ', original, 0x130)
    upstream_root = 0xF000  # XciStream writes here and verbatim copies the HEAD block.
    assert original_root == 0x10000 and original[upstream_root:original_root] == bytes(0x1000)
    data = bytearray(original[:upstream_root] + original[original_root:])
    delta = (original_root - upstream_root) // 0x200
    for field, format_ in [(0x104, '<I'), (0x118, '<Q'), (0x18C, '<I')]:
        value, = struct.unpack_from(format_, data, field)
        struct.pack_into(format_, data, field, value - delta)
    struct.pack_into('<Q', data, 0x130, upstream_root)
    assert hashlib.sha256(data[upstream_root:upstream_root + root_size]).digest() == data[0x140:0x160]
    destination.write_bytes(data)
    return destination


def container_files(data, base, end, magic, allow_final_padding=False):
    assert 0 <= base < end <= len(data)
    got, count, names_size, _ = struct.unpack_from('<4sIII', data, base)
    assert got == magic, (got, magic, hex(base))
    entry_size = {b'PFS0': 24, b'HFS0': 64}[magic]
    names = base + 16 + count * entry_size
    payload = names + names_size
    assert payload <= end
    entries = {}
    for row in range(count):
        offset, size, name_offset, _ = struct.unpack_from('<QQII', data, base + 16 + row * entry_size)
        start = payload + offset
        stop = start + size
        if stop > end and allow_final_padding:
            assert row == count - 1 and start < end < stop and stop == ((end + 0x1ff) & ~0x1ff)
            stop = end
        assert name_offset < names_size and stop <= end
        first = names + name_offset
        last = data.index(b'\0', first, payload)
        name = data[first:last].decode('ascii')
        assert name and name not in entries
        entries[name] = (start, stop)
    return entries


def named_files(path):
    data = path.read_bytes()
    if path.suffix in ('.nsp', '.nsz'):
        tables = {'': container_files(data, 0, len(data), b'PFS0')}
    else:
        root, = struct.unpack_from('<Q', data, 0x130)
        partitions = container_files(data, root, len(data), b'HFS0', allow_final_padding=path.suffix == '.xcz')
        tables = {name + '/': container_files(data, *entry, b'HFS0') for name, entry in partitions.items()}
    return {directory + name: data[start:end]
            for directory, entries in tables.items() for name, (start, end) in entries.items()}


def assert_original_payloads(source, package, work, decompress, expect_ctr):
    original = named_files(source)
    restored = {}
    for name, contents in named_files(package).items():
        ncz = Path(name)
        if ncz.suffix == '.ncz':
            staging = work / ncz.parent
            staging.mkdir(parents=True, exist_ok=True)
            compressed = staging / ncz.name
            compressed.write_bytes(contents)
            if expect_ctr:
                count, = struct.unpack_from('<Q', contents, 0x4008)
                assert count and all(struct.unpack_from('<Q', contents, 0x4020 + 64 * row)[0] == 3
                                     for row in range(count))
                block_header = 0x4010 + count * 64
                magic, version, mode, _, exponent, n, size = struct.unpack_from('<8sBBBBIQ', contents, block_header)
                assert (magic, version, mode) == (b'NCZBLOCK', 2, 1)
                lengths = struct.unpack_from(f'<{n}I', contents, block_header + 24)
                raw = sum(length == min(1 << exponent, size - index * (1 << exponent))
                          for index, length in enumerate(lengths))
                assert 0 < raw < n, (raw, n)
                print(f'  original CTR sections={count}, raw blocks={raw}, Zstandard blocks={n - raw}', flush=True)
            name = str(ncz.with_suffix('.nca'))
            decomp = staging / ncz.with_suffix('.nca').name
            decomp.unlink(missing_ok=True)
            decompress(compressed, staging, False, ({}, 0), None)
            assert decomp.is_file(), decomp
            contents = decomp.read_bytes()
        restored[name] = contents
    assert restored.keys() == original.keys(), (restored.keys(), original.keys())
    for name in restored:
        assert restored[name] == original[name], (name, len(restored[name]), len(original[name]))
    return {name: (len(data), hashlib.sha256(data).hexdigest()) for name, data in restored.items()}


def build_ctr_package(fixture, directory, content):
    probe = runpy.run_path(str(ROOT / 'Tests/check-switch-xci.py'))
    title = probe['TITLE']
    romfs = content / 'romfs'
    romfs.mkdir(exist_ok=True)
    (romfs / 'fixture.txt').write_text('Original RomFS message\n')
    (romfs / 'noise.bin').write_bytes(hashlib.shake_256(b'Handheld Studio original incompressible test data').digest(0x30000))
    control = content / 'control'
    control.mkdir(exist_ok=True)
    (control / 'control.nacp').write_bytes(probe['control_metadata'](title=title))

    def build(kind, arguments):
        output = content / kind
        output.mkdir(exist_ok=True)
        command = [fixture / 'hacPack/hacpack', '-k', fixture / 'fixture.keys', '--type', 'nca', '--ncatype', kind,
                   '--disttype', 'download', '--titleid', probe['TITLE_ID'], '--noselfsignncasig2', '-o', output]
        with (content / 'build.log').open('ab') as log:
            subprocess.run(command + arguments, cwd=content, stdout=log, stderr=log, check=True)
        archive, = output.glob('*.nca')
        return archive

    program = build('program', ['--exefsdir', fixture / 'exefs', '--romfsdir', romfs])
    properties = build('control', ['--romfsdir', control])
    manifest = build('meta', ['--titletype', 'application', '--programnca', program, '--controlnca', properties])
    return probe['build_nsp'](directory, (program, properties, manifest), name='Studio Public CTR.nsp')


def main():
    parser = argparse.ArgumentParser(description='Generate and verify upstream Switch compression fixtures.')
    parser.add_argument('fixture', type=Path, help='Verification files directory printed by check-switch-xci.py --build-only')
    source = parser.parse_args().fixture.resolve(strict=True)
    if not (UPSTREAM / 'nsz').is_dir():
        parser.error('Clone nicoboss/nsz 5.0.0 into .build/switch-nsz-qa/nsz-5.0.0 first.')
    assert subprocess.check_output(['git', '-C', UPSTREAM, 'rev-parse', 'HEAD'], text=True).strip() == REVISION
    sys.path.insert(0, str(UPSTREAM))
    from nsz import BlockCompressor, Decompressor, SolidCompressor
    from nsz.nut import Keys, Print
    from nsz.version import VERSION

    assert VERSION == '5.0.0'
    fixture_only_keys(source, Keys)
    Print.machineReadableOutput = True
    print('Upstream oracle', VERSION, REVISION, flush=True)
    original = WORK / 'original'
    original.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='ctr-', dir=WORK) as stage:
        sources = {
            'nsp': Path(shutil.copyfile(source / 'Handheld NCA Package Probe.nsp', original / 'Studio Public.nsp')),
            'xci': upstream_compatible_xci(source / 'Handheld XCI Probe.xci', original / 'Studio Public.xci'),
            'nsp-ctr': build_ctr_package(source, original, Path(stage)),
        }
    for kind, method in (('nsp', 'solid'), ('nsp', 'block'), ('xci', 'block'), ('nsp-ctr', 'block')):
        base = WORK / f'{kind}-{method}'
        source = sources[kind]
        output = base / 'compressed'
        restored = base / 'oracle'
        output.mkdir(exist_ok=True, parents=True)
        restored.mkdir(exist_ok=True, parents=True)
        if method == 'solid':
            file = SolidCompressor.solidCompress(source, 12, True, False, False, output, 0, {}, 0, None)
        else:
            file = BlockCompressor.blockCompress(source, 12, True, False, False, 14, output, 2, {}, 0)
        expected = output / (source.stem + ('.nsz' if kind.startswith('nsp') else '.xcz'))
        assert file == expected and expected.is_file(), (file, expected)
        assert b'NCZSECTN' in expected.read_bytes()
        assert (b'NCZBLOCK' in expected.read_bytes()) == (method == 'block')
        oracle = restored / source.name
        oracle.unlink(missing_ok=True)
        Decompressor.decompress(expected, restored, False, ({}, 0), None)
        assert oracle.is_file(), oracle
        manifest = assert_original_payloads(source, expected, base / 'payload-oracle', Decompressor.decompress,
                                            expect_ctr=kind == 'nsp-ctr')
        print(f'PASS {kind}-{method} original={digest(source)} {source.stat().st_size} compressed={digest(expected)} {expected.stat().st_size}'
              f' upstream decoded={digest(oracle)} {oracle.stat().st_size} (raw package diagnostic only)'
              f' ({len(manifest)} identical standalone-decoded named payloads)', flush=True)
        for name, (length, sha) in sorted(manifest.items()):
            print(f'  {name}: {length} {sha}')


if __name__ == '__main__':
    main()

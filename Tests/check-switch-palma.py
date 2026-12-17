#!/usr/bin/env python3
"""Build and exercise the original Switch Palma diagnostic in an isolated Eden profile."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import runpy
import shutil
import tempfile

TESTS = Path(__file__).resolve().parent
ROOT = TESTS.parent
WORK = ROOT / '.build/switch-palma-qa'
TOOLS = runpy.run_path(str(TESTS / 'build-switch-motion-fixture.py'))
MOD = runpy.run_path(str(TESTS / 'switch-mod-probe.py'))
SOURCE = TESTS / 'switch-palma-guest.c'
NRO = 'Palma Application Data Probe.nro'
MAIN = 'Palma Application Data Probe.nsp'
ISOLATION = 'Palma Isolation Probe.nsp'
MAIN_ID = '0100000012ABA000'
ISOLATION_ID = '0100000012ABC000'
EXPECTED = '8a4764a5'
RECIPE = TOOLS['COMPILE'].replace('switch-motion-guest.c', SOURCE.name).replace(
    'Switch Motion Diagnostic', 'Palma Application Data Probe'
).replace('motion.', 'palma.').replace('', '') + r'''
mkdir -p exefs-main exefs-isolation
"$DEVKITPRO/tools/bin/elf2nso" palma.elf exefs-main/main
cp exefs-main/main exefs-isolation/main
"$DEVKITPRO/tools/bin/npdmtool" main.json exefs-main/main.npdm
"$DEVKITPRO/tools/bin/npdmtool" isolation.json exefs-isolation/main.npdm
"$DEVKITPRO/tools/bin/build_pfs0" exefs-main "Palma Application Data Probe.nsp"
"$DEVKITPRO/tools/bin/build_pfs0" exefs-isolation "Palma Isolation Probe.nsp"
'''


def build_fixtures():
    WORK.mkdir(exist_ok=True, parents=True)
    sdk = TOOLS['SDK']
    sdk.mkdir(exist_ok=True, parents=True)
    template = json.loads((TESTS / 'switch-exefs-guest.json').read_text())
    with tempfile.TemporaryDirectory(prefix='palma-guest.', dir=sdk) as path:
        trial = Path(path)
        shutil.copyfile(SOURCE, trial / SOURCE.name)
        for output, title, label in (('main.json', MAIN_ID, 'Palma Data A'),
                                     ('isolation.json', ISOLATION_ID, 'Palma Data B')):
            metadata = {**template, 'name': label, 'filesystem_access': {'permissions': '0x200000'}}
            for key in ('program_id', 'program_id_range_min', 'program_id_range_max'):
                metadata[key] = '0x' + title
            (trial / output).write_text(json.dumps(metadata) + '\n')
        TOOLS['build_in_lima'](trial, [], compile_recipe=RECIPE)
        for output, name in (('palma.nro', NRO), (MAIN, MAIN), (ISOLATION, ISOLATION)):
            shutil.copyfile(trial / output, WORK / name)
            print(f'{WORK / name} ({(WORK / name).stat().st_size} bytes)', flush=True)


def run_phase(executable, profile, environment, config, phase, fixture, title_id=None):
    sd = profile / 'data/eden/sdmc'
    sd.mkdir(exist_ok=True, parents=True)
    marker = sd / 'hhs-palma-phase.txt'
    if phase == 'roundtrip':
        marker.unlink(missing_ok=True)
    else:
        marker.write_text(phase + '\n')
    capture = profile / f'{phase}.log'
    contents = MOD['run_guest']([executable, '--config', config, '--game', WORK / fixture],
                                profile, environment, capture, (f'HHS-PALMA end phase={phase}'.encode(),))
    if title_id and title_id.encode() not in contents:
        raise SystemExit(f'Eden did not log title {title_id} in {capture}')
    notes = [line.decode(errors='replace').split('\x1b')[0] for line in
             re.findall(rb'HHS-PALMA [^\r\n]+', contents)]
    print('\n'.join(notes), flush=True)
    return contents, capture


def check(executable, old_baseline, fixture):
    with executable.open('rb') as data:
        executable_hash = hashlib.file_digest(data, 'sha256').hexdigest()
    print(f'Eden exact binary {executable}; SHA-256 {executable_hash}', flush=True)
    profile = Path(tempfile.mkdtemp(prefix='palma-profile-', dir=WORK))
    print(f'Isolated headless logs: {profile}', flush=True)
    environment, config = MOD['prepare_trial'](profile)
    environment = {name: value for name, value in environment.items()
                   if not name.startswith(('HANDHELD_', 'DYLD_'))}
    for key, folder in (('HOME', 'home'), ('CFFIXED_USER_HOME', 'home'), ('TMPDIR', 'tmp'),
                        ('HANDHELD_DATA', 'studio')):
        path = profile / folder
        path.mkdir(exist_ok=True)
        environment[key] = str(path)

    if old_baseline:
        title = None if fixture == NRO else MAIN_ID
        contents, capture = run_phase(executable, profile, environment, config, 'roundtrip', fixture, title)
        expected = (b'write rc=00000000', b'write event=0000ea01', b'read rc=00000000',
                    b'read event=0000ea01', b'end phase=roundtrip write=0 read=0 exact=0 verdict=FAIL')
        if not all(b'HHS-PALMA ' + fragment in contents for fragment in expected):
            raise SystemExit(f'Old Palma asynchronous stub did not match expectations in {capture}')
        return

    storage = profile / 'data/eden/nand/palma'
    for phase, game, title, expected in (
        ('roundtrip', MAIN, MAIN_ID, EXPECTED), ('cold', MAIN, MAIN_ID, EXPECTED),
        ('empty', ISOLATION, ISOLATION_ID, 'e6a1d1c5'),
    ):
        contents, capture = run_phase(executable, profile, environment, config, phase, game, title)
        expected_end = f'HHS-PALMA end phase={phase} write=1 read=1 exact=1 verdict=PASS'.encode()
        if expected_end not in contents or f'expected={expected}'.encode() not in contents:
            raise SystemExit(f'Palma {phase} did not match expected application bytes in {capture}')
    contents, capture = run_phase(executable, profile, environment, config, 'queue', NRO, '0000000000000000')
    if b'HHS-PALMA end phase=queue fifo=1 rejected=1 partial=1 edge=1 verdict=PASS' not in contents:
        raise SystemExit(f'Palma did not preserve FIFO, error and boundary semantics in {capture}')
    saved = storage / (MAIN_ID.lower() + '.bin')
    expected_bytes = bytes(((17 + 29 * i) ^ ((13 * i) >> 4)) & 255 for i in range(256))
    if sorted(storage.glob('*.bin')) != [saved] or saved.read_bytes() != expected_bytes:
        raise SystemExit(f'Expected one persisted 256-byte title slot in {profile}')
    print('A cold process read the original bytes and a second title saw zeros in the same NAND.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-only', action='store_true')
    parser.add_argument('--reuse-fixtures', action='store_true')
    parser.add_argument('--baseline', choices=('nro', 'nsp'), help='expect old acknowledgements without events')
    parser.add_argument('--eden-cli', type=Path, default=MOD['EXEFS']['EDEN'])
    args = parser.parse_args()
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    if not args.reuse_fixtures:
        build_fixtures()
    if not args.build_only:
        check(args.eden_cli.resolve(), args.baseline, NRO if args.baseline == 'nro' else MAIN)

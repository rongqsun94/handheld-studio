#!/usr/bin/env python3
"""Probe signed Switch and 3DS metadata using public and original local fixtures."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
AUDIT = ROOT / 'dist/Handheld Studio.app/Contents/Helpers/HandheldAudit'
PUBLIC = ROOT / '.build/fixtures'
SWITCH_TITLE = '0100000012AB2000'
MINESWEEPER_TITLE = '000400000032E500'


def probe(inputs, *, keys=None, catalog=None, boot=False):
    arguments = [AUDIT]
    if keys is not None:
        arguments += ['--switch-keys', keys]
    if catalog is not None:
        arguments += ['--catalog', catalog]
    if boot:
        arguments.append('--boot')
    return json.loads(subprocess.check_output(arguments + inputs, text=True))


def make_encrypted_test_copy(source, target):
    image = bytearray(source.read_bytes())
    assert image[0x100:0x104] == b'NCSD'
    ncch = int.from_bytes(image[0x120:0x124], 'little') * 0x200
    assert image[ncch+0x100:ncch+0x104] == b'NCCH' and image[ncch+0x18f] & 4
    # Simulate the header flag only. The public game data and the source file stay unchanged.
    image[ncch+0x18f] &= ~4
    target.write_bytes(image)


def verify_3ds(temporary):
    retail_container = PUBLIC / 'minesweeper.cci'
    simulated = temporary / 'Simulated encrypted.3ds'
    broken = temporary / 'Truncated.3ds'
    make_encrypted_test_copy(retail_container, simulated)
    broken.write_bytes(retail_container.read_bytes()[:0x4000])
    report = probe([retail_container, simulated, broken, PUBLIC/'minesweeper.cia', PUBLIC/'2048-3ds.3dsx'], boot=True)
    files = {Path(row['path']).name: row for row in report['files']}
    clear = files[retail_container.name]
    encrypted = files[simulated.name]
    truncated = files[broken.name]
    assert clear['threeDS']['status'] == 'clearExecutable' and clear['threeDS']['titleID'] == MINESWEEPER_TITLE
    assert clear['threeDS']['productCode'] == 'CTR-P-KAMM' and clear['boot']['status'] == 'rendered'
    assert encrypted['threeDS']['status'] == 'encryptedExecutable' and encrypted['threeDS']['titleID'] == MINESWEEPER_TITLE
    assert encrypted['boot']['status'] == 'requiresDecrypted3DSBackup'
    assert truncated['threeDS']['status'] == 'invalid' and truncated['boot']['status'] == 'invalid3DSContainer'
    assert files['minesweeper.cia']['threeDS']['status'] == 'installableApplication'
    assert files['minesweeper.cia']['boot']['status'] == 'requiresEngineInstallation'
    assert files['2048-3ds.3dsx']['boot']['status'] == 'rendered'
    print('PASS signed 3DS probe rendered Minesweeper and 2048, distinguished the CIA, and identified encrypted and truncated simulations.')
    return report


def verify_switch(temporary, fixtures):
    packages = [fixtures/name for name in ('Handheld XCI Probe.xci', 'Handheld Prefixed XCI Probe.xci',
                                          'Handheld NCA Package Probe.nsp')]
    standalone = fixtures/'Handheld ExeFS Probe.nsp'
    program, = (fixtures/'gamecard-contents/program').glob('*.nca')
    keys = fixtures/'fixture.keys'
    catalog = temporary/'catalog.json'
    catalog.write_text(json.dumps({'schemaVersion':1, 'titles':[{
        'id':'local-switch-fixture', 'name':'Original Switch fixture', 'generation':0, 'platform':'switch',
        'identifiers':[{'kind':'titleId', 'value':SWITCH_TITLE, 'region':'local', 'source':'project fixture'}]
    }]}))
    report = probe(packages+[standalone,program], keys=keys, catalog=catalog, boot=True)
    rows = {Path(row['path']).name:row for row in report['files']}
    for package in packages:
        row = rows[package.name]
        assert row['switchGame'] == {'status':'baseGame','titleID':SWITCH_TITLE}
        assert row['catalogTitleID'] == 'local-switch-fixture' and row['boot']['status'] == 'externalEngineRequired'
    assert report['titles'][0]['matchingFiles'] == 3 and report['titles'][0]['nativeBootFiles'] == 0
    assert rows[standalone.name]['switchGame']['status'] == 'standaloneProgram'
    assert rows[program.name]['switchGame']['status'] == 'programOnly'
    assert all('catalogTitleID' not in rows[path.name] for path in (standalone,program))
    no_keys = probe([packages[0]])['files'][0]
    assert no_keys['switchGame']['status'] == 'missingHeaderKey' and 'identity' not in no_keys['inspection']
    wrong = temporary/'wrong.keys'
    wrong.write_text('header_key = '+'a5'*32+'\n')
    assert probe([packages[0]], keys=wrong)['files'][0]['switchGame']['status'] == 'unreadable'
    print('PASS normal XCI, prefixed XCI and NSP match the fixture catalog. Loose NCA and ExeFS stay separate; missing and incorrect keys leave the ID unset.')
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--switch-fixtures', type=Path, required=True, help='output directory from check-switch-xci.py')
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    key = args.switch_fixtures/'fixture.keys'
    initial_key = hashlib.sha256(key.read_bytes()).digest()
    with tempfile.TemporaryDirectory(prefix='HandheldReadiness-') as folder:
        switch = verify_switch(Path(folder), args.switch_fixtures)
        three_ds = verify_3ds(Path(folder))
    assert hashlib.sha256(key.read_bytes()).digest() == initial_key
    if args.report:
        args.report.write_text(json.dumps({'switch':switch, 'threeDS':three_ds}, indent=2, ensure_ascii=False)+'\n')


if __name__ == '__main__':
    main()

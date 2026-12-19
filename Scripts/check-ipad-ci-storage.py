#!/usr/bin/env python3
"""Measure the project and the selected simulator before CI removes its temporary files."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys

from ci_storage import LIMIT_KIB, measure, save


def simulator_paths(udid):
    listing = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', '--json']))
    matches = [device for runtime in listing['devices'].values() for device in runtime
               if device['udid'].casefold() == udid.casefold()]
    if len(matches) != 1 or not matches[0].get('dataPath'):
        raise ValueError(f'Cannot identify storage for simulator {udid}')
    device = matches[0]
    paths = {'simulatorData': Path(device['dataPath']).resolve(strict=True)}
    if device.get('logPath'):
        paths['simulatorLogs'] = Path(device['logPath'])
    return paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--phase', choices=('before-tests', 'before-cleanup'), required=True)
    parser.add_argument('--device', required=True)
    parser.add_argument('--derived-data', type=Path, required=True)
    parser.add_argument('--fixtures', type=Path, required=True)
    args = parser.parse_args()
    if args.report.is_file():
        report = json.loads(args.report.read_text())
        if report['simulatorUDID'] != args.device:
            parser.error('The storage report belongs to a different simulator')
    else:
        report = {'schemaVersion': 1, 'simulatorUDID': args.device, 'limitKiB': LIMIT_KIB,
                  'sampledPeakKiB': 0, 'samples': []}

    sample = {'phase': args.phase, 'time': datetime.now(timezone.utc).isoformat()}
    report['samples'].append(sample)
    try:
        paths = {'project': args.project, 'derivedData': args.derived_data, 'fixtures': args.fixtures}
        paths.update(simulator_paths(args.device))
        sample['components'] = measure(paths)
        total = sum(value.get('kib', 0) for value in sample['components'].values())
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sample['error'] = str(error)
        save(args.report, report)
        print(f'Could not measure iPad CI storage: {error}', file=sys.stderr)
        return 1

    sample['totalKiB'] = total
    report['sampledPeakKiB'] = max(report['sampledPeakKiB'], total)
    save(args.report, report)
    print(f"iPad CI storage ({args.phase}): {total} KiB, sampled peak {report['sampledPeakKiB']} KiB")
    if report['sampledPeakKiB'] > LIMIT_KIB:
        print('Project, iPad simulator and test outputs exceed the 40 GB limit.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())

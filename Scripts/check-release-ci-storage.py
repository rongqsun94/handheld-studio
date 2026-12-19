#!/usr/bin/env python3
"""Record release output and staging storage before the working copies are removed."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import subprocess
import sys

from ci_storage import LIMIT_KIB, measure, save


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project', type=Path, required=True)
    parser.add_argument('--report', type=Path, required=True)
    parser.add_argument('--phase', required=True, choices=(
        'after-build', 'package-before-publish', 'package-before-cleanup',
        'verify-extracted', 'verify-before-cleanup',
    ))
    parser.add_argument('--staging', type=Path)
    parser.add_argument('--archive', type=Path)
    args = parser.parse_args()
    if args.phase != 'after-build' and (args.staging is None or args.archive is None):
        parser.error('A staging and archive path are required for package and verification phases')

    project = args.project.resolve(strict=True)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    if args.report.is_file() and args.phase != 'after-build':
        report = json.loads(args.report.read_text())
        if report.get('project') != str(project) or report.get('scope') != 'macos-release':
            parser.error('The storage report belongs to a different project or CI task')
    else:
        report = {'schemaVersion': 1, 'scope': 'macos-release', 'project': str(project),
                  'limitKiB': LIMIT_KIB, 'sampledPeakKiB': 0, 'samples': []}

    paths = {'project': project}
    if args.staging is not None:
        paths['staging'] = args.staging
    if args.archive is not None:
        paths['archive'] = args.archive
        paths['archiveReceipt'] = args.archive.with_name(args.archive.name + '.sha256')
    sample = {'phase': args.phase, 'time': datetime.now(timezone.utc).isoformat()}
    report['samples'].append(sample)
    try:
        sample['components'] = measure(paths)
        sample['totalKiB'] = sum(value.get('kib', 0) for value in sample['components'].values())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sample['error'] = str(error)
        save(args.report, report)
        print(f'Could not measure macOS release CI storage: {error}', file=sys.stderr)
        return 1

    total = sample['totalKiB']
    report['sampledPeakKiB'] = max(report['sampledPeakKiB'], total)
    save(args.report, report)
    print(f"macOS release CI storage ({args.phase}): {total} KiB, sampled peak {report['sampledPeakKiB']} KiB")
    if report['sampledPeakKiB'] > LIMIT_KIB:
        print('Project and macOS release staging exceed the 40 GB limit.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())

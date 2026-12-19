#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

arguments=(test --jobs "${HANDHELD_BUILD_JOBS:-3}" --no-parallel --filter nativeSoftware3DSMetalAndRasterMeasurement)
if [[ "${1:-}" == --skip-build ]]; then
    arguments+=(--skip-build)
    shift
fi
if [[ $# -gt 1 ]]; then
    printf 'Usage: %s [--skip-build] [REPORT_PARENT]\n' "$0" >&2
    exit 2
fi

fixture=.build/fixtures/2048-3ds.3dsx
if [[ ! -r "$fixture" ]]; then
    printf 'Prepare the pinned fixture with python3 Scripts/fetch-fixtures.py --fixture 2048-3ds.3dsx\n' >&2
    exit 1
fi

parent="${1:-.build/performance}"
mkdir -p "$parent"
parent="$(cd -- "$parent" && pwd)"
report="$(mktemp -d "$parent/software-azahar.XXXXXX")"
HANDHELD_MEASURE_SOFTWARE_AZAHAR=1 HANDHELD_PERF_REPORT="$report/last-session.json" \
    swift "${arguments[@]}" 2>&1 | tee "$report/mounted.log"

python3 - "$report" "$fixture" <<'PY'
import json
from pathlib import Path
import runpy
import sys

directory, fixture = map(Path, sys.argv[1:])
marker = 'HHS_SOFTWARE_AZAHAR_MEASUREMENT '
lines = (directory / 'mounted.log').read_text().splitlines()
samples = [json.loads(line.split(marker, 1)[1]) for line in lines if marker in line]
if len(samples) != 2 or {sample['mode'] for sample in samples} != {'metal', 'raster'}:
    sys.exit('Expected one measurement for Metal and one for CoreGraphics.')

pins = runpy.run_path('Scripts/fetch-fixtures.py')['FIXTURES']
fixture_sha256 = next(pin.sha256 for pin in pins if pin.name == fixture.name)
metal, raster = sorted(samples, key=lambda entry: entry['mode'])
for sample in samples:
    if (sample['renderer'] != 'software-3ds' or (sample['width'], sample['height']) != (400, 480)
            or sample['fixtureSHA256'] != fixture_sha256):
        sys.exit('Expected the pinned fixture at native software 3DS resolution in both sessions.')
    if sample['playback']['count'] < 60 or sample['screenshots']['count'] != 5:
        sys.exit('A session did not complete the measured playback and screenshot samples.')
if not metal['coreSHA256'] or metal['coreSHA256'] != raster['coreSHA256']:
    sys.exit('The sessions did not load the same Azahar core.')

output = directory / 'comparison.json'
output.write_text(json.dumps({'schemaVersion': 1, 'fixture': fixture.name, 'samples': samples},
                             indent=2, sort_keys=True) + '\n')
print(f'Wrote {output}')
PY

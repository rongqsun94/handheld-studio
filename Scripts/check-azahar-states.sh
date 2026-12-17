#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
core="${1:-$project_dir/Cores/$(uname -m)/azahar_states_libretro.dylib}"
fixtures="$project_dir/.build/fixtures"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-azahar-check.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

if [[ ! -r "$core" ]]; then
    printf '%s\n' 'Build the patched Azahar core with Scripts/build-azahar.sh first.' >&2
    exit 1
fi
if [[ ! -r "$fixtures/2048-3ds.3dsx" || ! -r "$fixtures/minesweeper.cia" ]]; then
    printf '%s\n' 'Download the open test fixtures with python3 Scripts/fetch-fixtures.py first.' >&2
    exit 1
fi
python3 "$project_dir/Tests/create-3ds-cartridge-fixture.py" "$fixtures/minesweeper.cia" "$scratch"
xcrun clang -std=c11 -Wall -Wextra -Werror -O2 \
    -I "$project_dir/Sources/RetroBridge/include" \
    "$project_dir/Sources/RetroBridge/RetroBridge.c" \
    "$project_dir/Tests/azahar-state-smoke.c" -o "$scratch/check"

python3 - "$scratch" "$core" "$fixtures" <<'PY'
from pathlib import Path
import subprocess
import sys

scratch, core, fixtures = map(Path, sys.argv[1:])
for label, game in (
    ('2048', fixtures / '2048-3ds.3dsx'),
    ('MINESWEEPER', scratch / 'minesweeper.cci'),
):
    for repetition in range(2):
        profile = scratch / f'{label}-{repetition}'
        system = profile / 'system'
        saves = profile / 'saves'
        system.mkdir(parents=True)
        saves.mkdir()
        subprocess.run([scratch / 'check', core, game, system, saves, label], check=True, timeout=45)
PY

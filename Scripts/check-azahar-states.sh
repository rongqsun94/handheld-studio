#!/bin/bash
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cores="$project_dir/Cores/$(uname -m)"
default_core="$cores/azahar_vulkan_libretro.dylib"
if [[ ! -r "$default_core" && -r "$cores/azahar_states_libretro.dylib" ]]; then
    default_core="$cores/azahar_states_libretro.dylib"
fi
core="${1:-$default_core}"
fixtures="$project_dir/.build/fixtures"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-azahar-check.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT

if [[ ! -r "$core" ]]; then
    printf '%s\n' 'Build the patched Azahar core with Scripts/build-azahar.sh --vulkan first.' >&2
    exit 1
fi
if [[ ! -r "$fixtures/2048-3ds.3dsx" || ! -r "$fixtures/minesweeper.cia" ]]; then
    printf '%s\n' 'Download the open test fixtures with python3 Scripts/fetch-fixtures.py first.' >&2
    exit 1
fi
python3 "$project_dir/Tests/create-3ds-cartridge-fixture.py" "$fixtures/minesweeper.cia" "$scratch"
"$project_dir/Scripts/clang-retro-bridge.sh" -std=c11 -Wall -Wextra -Werror -O2 \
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

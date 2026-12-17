#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
core_dir="${1:-$project_dir/Cores/$(uname -m)}"
fixture_dir="${2:-$project_dir/.build/fixtures}"
scratch_dir="$(mktemp -d "${TMPDIR:-/tmp}/handheld-studio-smoke.XXXXXX")"
trap 'rm -rf -- "$scratch_dir"' EXIT

mkdir -p "$scratch_dir/system" "$scratch_dir/saves"
python3 "$project_dir/Tests/create-3ds-cartridge-fixture.py" "$fixture_dir/minesweeper.cia" "$fixture_dir"
xcrun clang -std=c11 -Wall -Wextra -Werror -O2 \
    -I "$project_dir/Sources/RetroBridge/include" \
    "$project_dir/Sources/RetroBridge/RetroBridge.c" \
    "$project_dir/Tests/native-core-smoke.c" \
    -o "$scratch_dir/native-core-smoke"

"$scratch_dir/native-core-smoke" "$core_dir" "$fixture_dir" "$scratch_dir/system" "$scratch_dir/saves"

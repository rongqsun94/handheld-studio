#!/bin/bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ $# -lt 2 || $# -gt 3 ]]; then
    printf 'Usage: %s CANDIDATE_CORE STEREO_ROM [V0.86.3_ARM64_ZIP]\n' "$0" >&2
    exit 2
fi
candidate="$1"
fixture="$2"
if [[ ! -s "$candidate" || ! -s "$fixture" ]]; then
    printf 'Missing Azahar candidate or stereo fixture.\n' >&2
    exit 1
fi
lipo -verify_arch arm64 "$candidate"

scratch="$(mktemp -d "${TMPDIR:-/tmp}/handheld-azahar-anaglyph.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
archive="${3:-${HANDHELD_CI_LEGACY_MACOS_ZIP:-}}"
archive_option=--archive
if [[ -z "$archive" ]]; then
    archive="$scratch/historical-macos.zip"
    archive_option=--download
fi
python3 "$root/Scripts/prepare-historical-cores.py" "$archive_option" "$archive" --output-dir "$scratch/cores" \
    --core azahar_vulkan_libretro.dylib --candidate "$candidate" --fixture "$fixture"
previous="$scratch/cores/azahar_vulkan_libretro.dylib"

mkdir -p "$scratch/system" "$scratch/saves"
"$root/Scripts/clang-retro-bridge.sh" -std=c11 -Wall -Wextra -Werror -O2 \
    "$root/Tests/azahar-anaglyph-atlas.c" -o "$scratch/check"
"$scratch/check" "$candidate" "$previous" "$fixture" "$scratch/system" "$scratch/saves"
